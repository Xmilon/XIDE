//! What XIDE needs from an iPhone connected by USB. The first argument after the command is the iPhone's ID (UDID).
//!
//! xide-phone devices: "<name>\t<udid>" for each iPhone on USB.
//! xide-phone run <udid> <bundle id>: opens an app and prints what it writes
//!   until it ends. The first line is "opened <the app's ID on the iPhone>".
//!   SIGTERM or SIGINT ends the app, as Stop in the IDE does.
//! xide-phone launcher-run <udid> <.app folder>: the same inside XLauncher, which installs the app first (launcher.rs).
//!   "[Copying]" and "[Installing]" come before "opened XLauncher:<the app's name>". SIGTERM or SIGINT ends XLauncher too.
//! xide-phone tweak-run <udid> <.deb file> <bundle id>: adds a tweak to an app that XLauncher has, then the same as launcher-run,
//!   with "[Copying tweak]" and "[Adding tweak]". After "opened" comes one line "XLauncher: <warning>" for each warning.
//! xide-phone install <udid> <signed .app folder or .ipa>: puts it on the iPhone (install.rs).
//! xide-phone stop <udid> <bundle id>: ends the app if it is open. An
//!   installation can wait for ever for an app that is in front.
//! xide-phone serve <udid> [port]: the live screen and touches on 127.0.0.1 (serve.rs). With a pipe as its input it ends when
//!   the pipe closes.
//! xide-phone do <udid> <command>...: taps, looks and types, in order (command.rs). Positions go from 0 0 (top left) to 1 1.
//!   "only <bundle id>..." or "careful [<bundle id>...]" first limits the commands after it to some apps (guard.rs).
//! xide-phone decode <screen width> <screen height> <width> <height>: H.264 to RGBA (decode.rs).
//! xide-phone check <bundle id>: one line per iPhone: "<udid>\t<state>\t<the
//!   app's ID there, or ->". The states: untrusted, developer-off, ready. With
//!   Developer Mode off it also makes iOS show that switch in Settings.

mod command;
mod control;
mod decode;
mod elements;
mod ffmpeg;
mod guard;
mod h264;
mod install;
mod launcher;
mod screen;
mod serve;
mod sound;
mod stream;

use idevice::{
    IdeviceService, RsdService,
    amfi::AmfiClient,
    core_device::{AppServiceClient, OpenStdioSocketClient},
    core_device_proxy::CoreDeviceProxy,
    installation_proxy::InstallationProxyClient,
    lockdown::LockdownClient,
    provider::IdeviceProvider,
    rsd::RsdHandshake,
    tcp::handle::AdapterHandle,
    usbmuxd::{Connection, UsbmuxdAddr, UsbmuxdConnection},
};
use std::{error::Error, process::exit, time::Duration};
use tokio::{io::{AsyncReadExt, AsyncWriteExt, stdout}, time::timeout};

const SIGKILL: u32 = 9;

/// xtool puts "XTL-<account>." before the bundle ID it was given.
fn is_app(installed: &str, wanted: &str) -> bool {
    installed == wanted || installed.strip_prefix("XTL-").and_then(|r| r.split_once('.')).is_some_and(|(_, id)| id == wanted)
}

async fn check(wanted: &str) -> Result<(), Box<dyn Error>> {
    let mut usb = UsbmuxdConnection::default().await?;
    for d in usb.get_devices().await?.into_iter().filter(|d| d.connection_type == Connection::Usb) {
        let provider = d.to_provider(UsbmuxdAddr::from_env_var()?, "xide-phone");
        // Every service needs the pairing that "Trust" makes.
        let (state, app) = match InstallationProxyClient::connect(&provider).await {
            Err(_) => ("untrusted", None),
            Ok(mut apps) => {
                let app = apps.get_apps(Some("User"), None).await?.keys().find(|id| is_app(id, wanted)).cloned();
                let on = AmfiClient::connect(&provider).await?.get_developer_mode_status().await?;
                if !on { let _ = AmfiClient::connect(&provider).await?.reveal_developer_mode_option_in_ui().await; }
                (if on { "ready" } else { "developer-off" }, app)
            }
        };
        println!("{}\t{state}\t{}", d.udid, app.unwrap_or("-".into()));
    }
    Ok(())
}

/// The iPhone with this ID, on the cable.
async fn provider(udid: &str) -> Result<impl IdeviceProvider + use<>, Box<dyn Error>> {
    let mut usb = UsbmuxdConnection::default().await?;
    let device = usb.get_devices().await?.into_iter().find(|d| d.udid == udid && d.connection_type == Connection::Usb);
    Ok(device.ok_or("The iPhone is not connected with the cable.")?.to_provider(UsbmuxdAddr::from_env_var()?, "xide-phone"))
}

async fn devices() -> Result<(), Box<dyn Error>> {
    for device in UsbmuxdConnection::default().await?.get_devices().await? {
        if device.connection_type != Connection::Usb { continue; }
        // The name can be read before the user taps Trust.
        let provider = device.to_provider(UsbmuxdAddr::from_env_var()?, "xide-phone");
        let name = async { LockdownClient::connect(&provider).await?.get_value(Some("DeviceName"), None).await };
        let name = timeout(Duration::from_secs(3), name).await.ok().and_then(Result::ok).and_then(|n| n.as_string().map(|n| n.replace(['\t', '\n'], " ")));
        println!("{}\t{}", name.unwrap_or("iPhone".into()), device.udid);
    }
    Ok(())
}

#[cfg(unix)]
fn signals() -> std::io::Result<(tokio::signal::unix::Signal, tokio::signal::unix::Signal)> {
    use tokio::signal::unix::{SignalKind, signal};
    Ok((signal(SignalKind::terminate())?, signal(SignalKind::interrupt())?))
}

/// Ctrl-Break, which a program can send to another one's process group, is the nearest thing to SIGTERM.
#[cfg(windows)]
fn signals() -> std::io::Result<(tokio::signal::windows::CtrlBreak, tokio::signal::windows::CtrlC)> {
    Ok((tokio::signal::windows::ctrl_break()?, tokio::signal::windows::ctrl_c()?))
}

#[cfg(unix)]
fn input_is_pipe() -> bool {
    use std::os::unix::fs::FileTypeExt;
    std::fs::metadata("/dev/stdin").is_ok_and(|input| input.file_type().is_fifo())
}

#[cfg(windows)]
fn input_is_pipe() -> bool {
    use std::os::windows::io::{AsRawHandle, RawHandle};
    #[link(name = "kernel32")]
    unsafe extern "system" { fn GetFileType(file: RawHandle) -> u32; }
    const FILE_TYPE_PIPE: u32 = 3;
    // SAFETY: it only looks at the handle, and an invalid one gives "unknown".
    unsafe { GetFileType(std::io::stdin().as_raw_handle()) == FILE_TYPE_PIPE }
}

/// SIGTERM or SIGINT.
async fn stopped() {
    let Ok((mut term, mut int)) = signals() else { return std::future::pending().await };
    tokio::select! { _ = term.recv() => {}, _ = int.recv() => {} }
}

/// As `stopped`, and when a program that started `serve` with a pipe as its input is gone: XIDE can end without a
/// signal to its helpers, and one left behind keeps the iPhone's lock.
async fn stopped_or_alone() {
    let (gone, alone) = tokio::sync::oneshot::channel::<()>();
    // A thread, as tokio waits for its own reads of the input before it exits.
    if input_is_pipe() {
        std::thread::spawn(move || { let _ = std::io::copy(&mut std::io::stdin(), &mut std::io::sink()); drop(gone); });
        tokio::select! { _ = stopped() => {}, _ = alone => {} }
    } else { stopped().await }
}

/// The iPhone's app service can accept a request and never answer it.
async fn answered<T>(request: impl Future<Output = T>) -> Result<T, &'static str> {
    timeout(Duration::from_secs(20), request).await.map_err(|_| "The iPhone's app service does not answer. Restart the iPhone, then try again.")
}

/// Where the app's programs are. Process URLs and installed paths may differ in a leading /private.
fn program_folder(details: &plist::Value) -> Result<String, &'static str> {
    let folder = details.as_dictionary().and_then(|d| d.get("Path")).and_then(|p| p.as_string()).ok_or("The iPhone did not say where the app is.")?;
    Ok(format!("{}/", folder.trim_start_matches("/private")))
}

/// The running processes whose program is inside the folder, and the service that listed them.
async fn processes(adapter: &mut AdapterHandle, services: &mut RsdHandshake, folder: &str) -> Result<(AppServiceClient<control::Stream>, Vec<(u32, String)>), Box<dyn Error>> {
    let mut service = answered(AppServiceClient::connect_rsd(adapter, services)).await??;
    let all = answered(service.list_processes()).await??;
    let inside = all.into_iter().filter_map(|p| Some((p.pid, p.executable_url?.relative))).filter(|(_, program)| program.contains(folder)).collect();
    Ok((service, inside))
}

/// Ends every process whose program is inside the folder.
async fn end(adapter: &mut AdapterHandle, services: &mut RsdHandshake, folder: &str) -> Result<(), Box<dyn Error>> {
    let (mut service, running) = processes(adapter, services, folder).await?;
    let mut result = Ok(());
    for (pid, _) in running { if let Err(e) = answered(service.send_signal(pid, SIGKILL)).await? { result = Err(e); } }
    // An app can take its helpers with it, and a signal to one that is gone fails.
    if result.is_err() && processes(adapter, services, folder).await?.1.is_empty() { return Ok(()); }
    Ok(result?)
}

async fn run(command: &str, udid: &str, wanted: &str) -> Result<(), Box<dyn Error>> {
    let provider = provider(udid).await?;
    let apps = InstallationProxyClient::connect(&provider).await?.get_apps(Some("User"), None).await?;
    let app = apps.iter().find(|(id, _)| is_app(id, wanted));
    if app.is_none() && command == "stop" { return Ok(()); }
    let (app, details) = app.ok_or(format!("{wanted} is not installed on the iPhone."))?;

    let proxy = CoreDeviceProxy::connect(&provider as &dyn IdeviceProvider).await?;
    let port = proxy.tunnel_info().server_rsd_port;
    let mut adapter = proxy.create_software_tunnel()?.to_async_handle();
    let mut services = RsdHandshake::new(adapter.connect(port).await?).await?;
    if command == "stop" { return end(&mut adapter, &mut services, &program_folder(details)?).await; }
    control::ready(&mut adapter, &mut services).await?;
    let mut output = OpenStdioSocketClient::connect_rsd(&mut adapter, &mut services).await?;
    let id = output.read_uuid().await?;
    let mut service = AppServiceClient::connect_rsd(&mut adapter, &mut services).await?;
    // NSLog and os_log also go to the output, as with a debugger; without it iOS hides their text.
    let environment = plist::Dictionary::from_iter([("OS_ACTIVITY_DT_MODE", "enable"), ("NSUnbufferedIO", "YES")].map(|(k, v)| (k.to_string(), plist::Value::from(v))));
    let pid = answered(service.launch_application(app, &[], true, false, Some(environment), None, Some(id))).await??.pid;

    let mut out = stdout();
    out.write_all(format!("opened {app}\n").as_bytes()).await?;
    out.flush().await?;
    let (mut term, mut int) = signals()?;
    let mut buffer = vec![0; 16384];
    loop {
        tokio::select! {
            read = output.inner.read(&mut buffer) => match read {
                Ok(0) | Err(_) => return Ok(()),
                Ok(n) => { out.write_all(&buffer[..n]).await?; out.flush().await?; }
            },
            _ = term.recv() => break,
            _ = int.recv() => break,
        }
    }
    timeout(Duration::from_secs(3), service.send_signal(pid, SIGKILL)).await??;
    Ok(())
}

async fn start(args: &[String]) -> Result<(), Box<dyn Error>> {
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    match args[..] {
        ["devices"] => devices().await,
        ["check", app] => check(app).await,
        [command @ ("run" | "stop"), udid, app] => run(command, udid, app).await,
        ["install", udid, app] => install::run(udid, app).await,
        ["launcher-run", udid, app] => launcher::run(udid, app, stopped()).await,
        ["tweak-run", udid, deb, app] => launcher::tweak(udid, deb, app, stopped()).await,
        ["serve", udid] => serve::run(udid, 7310, stopped_or_alone()).await,
        ["serve", udid, port] => serve::run(udid, port.parse()?, stopped_or_alone()).await,
        ["do", udid, _, ..] => control::run(&provider(udid).await?, &args[2..].iter().map(|a| a.to_string()).collect::<Vec<_>>(), stopped()).await,
        ["decode", a, b, c, d] => decode::run((a.parse()?, b.parse()?), (c.parse()?, d.parse()?)),
        _ => { eprintln!("usage: xide-phone devices | check <bundle id> | run|stop <udid> <bundle id> | install <udid> <.app folder or .ipa> | launcher-run <udid> <.app folder> | tweak-run <udid> <.deb file> <bundle id> | do <udid> <command>... | serve <udid> [port] | decode <sizes>"); exit(2) }
    }
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    // idevice needs more stack than a default thread has.
    let worker = std::thread::Builder::new().stack_size(16 << 20).spawn(move || {
        let runtime = tokio::runtime::Builder::new_multi_thread().worker_threads(2).enable_all().build().unwrap();
        let done = runtime.block_on(start(&args)).map_err(|e| e.to_string());
        // Without waiting for a thread that still waits for the lock.
        runtime.shutdown_background();
        done
    }).unwrap();
    if let Err(e) = worker.join().unwrap() { eprintln!("{e}"); exit(1); }
}

#[tokio::test(start_paused = true)]
async fn gives_up_on_a_silent_iphone() {
    assert_eq!(answered(async { 1 }).await, Ok(1));
    assert!(answered(std::future::pending::<()>()).await.is_err());
}

#[test]
fn finds_the_app_xtool_renamed() {
    assert!(is_app("com.me.a", "com.me.a") && is_app("XTL-ABCD1234.com.me.a", "com.me.a"));
    assert!(!is_app("XTL-ABCD1234.com.me.ab", "com.me.a") && !is_app("other.com.me.a", "com.me.a"));
}
