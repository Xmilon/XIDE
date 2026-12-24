//! What XIDE's Run needs from an iPhone connected by USB.
//!
//! xide-phone run <udid> <bundle id>: opens an app and prints what it writes
//!   until it ends. The first line is "opened <the app's ID on the iPhone>".
//!   SIGTERM or SIGINT ends the app, as Stop in the IDE does.
//! xide-phone stop <udid> <bundle id>: ends the app if it is open. An
//!   installation can wait for ever for an app that is in front.
//! xide-phone check <bundle id>: one line per iPhone: "<udid>\t<state>\t<the
//!   app's ID there, or ->". The states: untrusted, developer-off, ready. With
//!   Developer Mode off it also makes iOS show that switch in Settings.

use idevice::{
    IdeviceService, RsdService,
    amfi::AmfiClient,
    core_device::{AppServiceClient, OpenStdioSocketClient},
    core_device_proxy::CoreDeviceProxy,
    installation_proxy::InstallationProxyClient,
    provider::IdeviceProvider,
    rsd::RsdHandshake,
    usbmuxd::{UsbmuxdAddr, UsbmuxdConnection},
};
use std::{error::Error, process::exit, time::Duration};
use tokio::{io::{AsyncReadExt, AsyncWriteExt, stdout}, signal::unix::{SignalKind, signal}, time::timeout};

const SIGKILL: u32 = 9;

/// xtool puts "XTL-<account>." before the bundle ID it was given.
fn is_app(installed: &str, wanted: &str) -> bool {
    installed == wanted || installed.strip_prefix("XTL-").and_then(|r| r.split_once('.')).is_some_and(|(_, id)| id == wanted)
}

async fn check(wanted: &str) -> Result<(), Box<dyn Error>> {
    let mut usb = UsbmuxdConnection::default().await?;
    for d in usb.get_devices().await?.into_iter().filter(|d| d.connection_type == idevice::usbmuxd::Connection::Usb) {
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

async fn run(command: &str, udid: &str, wanted: &str) -> Result<(), Box<dyn Error>> {
    let mut usb = UsbmuxdConnection::default().await?;
    let device = usb.get_devices().await?.into_iter().find(|d| d.udid == udid && d.connection_type == idevice::usbmuxd::Connection::Usb);
    let provider = device.ok_or("The iPhone is not connected with the cable.")?.to_provider(UsbmuxdAddr::from_env_var()?, "xide-phone");
    let apps = InstallationProxyClient::connect(&provider).await?.get_apps(Some("User"), None).await?;
    let app = apps.iter().find(|(id, _)| is_app(id, wanted));
    if app.is_none() && command == "stop" { return Ok(()); }
    let (app, details) = app.ok_or(format!("{wanted} is not installed on the iPhone."))?;

    let proxy = CoreDeviceProxy::connect(&provider as &dyn IdeviceProvider).await?;
    let port = proxy.tunnel_info().server_rsd_port;
    let mut adapter = proxy.create_software_tunnel()?.to_async_handle();
    let mut services = RsdHandshake::new(adapter.connect(port).await?).await?;
    if command == "stop" {
        // Process URLs and installed paths may differ in a leading /private.
        let folder = details.as_dictionary().and_then(|d| d.get("Path")).and_then(|p| p.as_string()).ok_or("The iPhone did not say where the app is.")?;
        let folder = format!("{}/", folder.trim_start_matches("/private"));
        let mut service = AppServiceClient::connect_rsd(&mut adapter, &mut services).await?;
        for p in service.list_processes().await? {
            if p.executable_url.is_some_and(|u| u.relative.contains(&folder)) { service.send_signal(p.pid, SIGKILL).await?; }
        }
        return Ok(());
    }
    let mut output = OpenStdioSocketClient::connect_rsd(&mut adapter, &mut services).await?;
    let id = output.read_uuid().await?;
    let mut service = AppServiceClient::connect_rsd(&mut adapter, &mut services).await?;
    // NSLog and os_log also go to the output, as with a debugger; without it iOS hides their text.
    let environment = plist::Dictionary::from_iter([("OS_ACTIVITY_DT_MODE", "enable"), ("NSUnbufferedIO", "YES")].map(|(k, v)| (k.to_string(), plist::Value::from(v))));
    let pid = service.launch_application(app, &[], true, false, Some(environment), None, Some(id)).await?.pid;

    let mut out = stdout();
    out.write_all(format!("opened {app}\n").as_bytes()).await?;
    out.flush().await?;
    let (mut term, mut int) = (signal(SignalKind::terminate())?, signal(SignalKind::interrupt())?);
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

#[tokio::main(flavor = "current_thread")]
async fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let done = match args.iter().map(String::as_str).collect::<Vec<_>>()[..] {
        ["check", app] => check(app).await,
        [command @ ("run" | "stop"), udid, app] => run(command, udid, app).await,
        _ => { eprintln!("usage: xide-phone run|stop <udid> <bundle id>, or check <bundle id>"); exit(2) }
    };
    if let Err(e) = done {
        eprintln!("{e}");
        exit(1);
    }
}

#[test]
fn finds_the_app_xtool_renamed() {
    assert!(is_app("com.me.a", "com.me.a") && is_app("XTL-ABCD1234.com.me.a", "com.me.a"));
    assert!(!is_app("XTL-ABCD1234.com.me.ab", "com.me.a") && !is_app("other.com.me.a", "com.me.a"));
}
