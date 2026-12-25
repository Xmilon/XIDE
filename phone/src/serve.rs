//! `serve`: the iPhone's screen as live H.264 and its touch screen, on 127.0.0.1 for XIDE's phone panel. GET / says what is
//! shown, /shot is a picture; WebSockets: /screen sends 1 byte type (1 decoder setup as avcC, 2 frame, 4 key frame), 8 bytes
//! microseconds and the data (AVCC); /input takes {"t": "down"|"move"|"up", "x", "y"}, {"t": "text", "s"}, {"t": "key", "k"}
//! and {"t": "sound", "on"}: the iPhone's sound plays here while someone watches /screen, unless that turned it off.

use crate::{command::{Command, Point}, control::{Any, Phone, lock, upright}, h264, provider, sound};
use base64::Engine;
use idevice::{IdeviceService, core_device::{build_frame_ack, build_keyframe_request, build_liveness, build_rctl, hid::TouchscreenContact, is_rtcp, RtpPacket}, lockdown::LockdownClient, provider::IdeviceProvider, tcp::handle::UdpSocketHandle};
use serde_json::{Value, json};
use sha1::{Digest, Sha1};
use std::{fs::File, io, sync::{Arc, Mutex, atomic::{AtomicBool, Ordering}}, time::Duration};
use tokio::{
    io::{AsyncBufReadExt, AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, BufReader},
    net::{TcpListener, TcpStream},
    sync::{Notify, broadcast, mpsc, oneshot},
    time::{Instant, sleep, sleep_until, timeout},
};

const CONFIG: u8 = 1;
const DELTA: u8 = 2;
const KEY: u8 = 4;

type Message = Arc<Vec<u8>>;

enum Ask {
    Touch { touching: bool, at: Point, first: bool },
    Text(String),
    Key(&'static str),
    Shot(oneshot::Sender<Result<Vec<u8>, String>>),
}

struct Shared {
    info: Mutex<Value>,
    /// Sent first to every new viewer, so its decoder can start.
    config: Mutex<Option<Message>>,
    frames: broadcast::Sender<Message>,
    keyframe: Notify,
    sound: AtomicBool,
    asks: mpsc::Sender<Ask>,
    start: Instant,
}

/// Until `stop` ends.
pub async fn run(udid: &str, port: u16, stop: impl Future<Output = ()>) -> Result<(), Any> {
    let listener = TcpListener::bind(("127.0.0.1", port)).await?;
    let (asks, received) = mpsc::channel(256);
    let shared = Arc::new(Shared {
        info: Mutex::new(json!({"device": null})), config: Mutex::new(None), frames: broadcast::channel(30).0,
        keyframe: Notify::new(), sound: AtomicBool::new(true), asks, start: Instant::now(),
    });
    let serve = async {
        loop {
            let (socket, _) = listener.accept().await?;
            socket.set_nodelay(true)?;
            let shared = shared.clone();
            tokio::spawn(async move { let _ = client(socket, &shared).await; });
        }
    };
    // Not spawned: idevice's errors cannot move between threads.
    tokio::select! { _ = keep_watching(udid, shared.clone(), received, stop) => Ok(()), result = serve => result }
}

async fn keep_watching(udid: &str, shared: Arc<Shared>, mut asks: mpsc::Receiver<Ask>, stop: impl Future<Output = ()>) {
    let mut stop = std::pin::pin!(stop);
    loop {
        match watch(udid, &shared, &mut asks, stop.as_mut()).await {
            Ok(()) => return,
            Err(e) => eprintln!("{e}"),
        }
        *shared.config.lock().unwrap() = None;
        *shared.info.lock().unwrap() = json!({"device": null});
        // Answer what came in meanwhile, so nobody waits for an iPhone that is gone.
        while let Ok(ask) = asks.try_recv() { if let Ask::Shot(reply) = ask { let _ = reply.send(Err("The iPhone is not connected.".into())); } }
        tokio::select! { _ = sleep(Duration::from_secs(1)) => {}, _ = stop.as_mut() => return }
    }
}

async fn about(provider: &dyn IdeviceProvider) -> Result<(String, String), Any> {
    let mut lockdown = LockdownClient::connect(provider).await?;
    lockdown.start_session(&provider.get_pairing_file().await?).await?;
    let name = lockdown.get_value(Some("DeviceName"), None).await?;
    let model = lockdown.get_value(Some("ProductType"), None).await?;
    Ok((name.as_string().unwrap_or_default().into(), model.as_string().unwrap_or_default().into()))
}

/// Ok once `stop` ended.
async fn watch(udid: &str, shared: &Shared, asks: &mut mpsc::Receiver<Ask>, mut stop: std::pin::Pin<&mut impl Future<Output = ()>>) -> Result<(), Any> {
    let connect = async {
        let provider = provider(udid).await?;
        let about = about(&provider).await?;
        // Starting a stream ends the one of another run, and its touches with it.
        let _turn = lock(true).await?;
        // With limits: an iPhone that never answers would keep the lock, and every other run waiting, for good. The first
        // one is long because it may load Apple's developer image.
        let silent = |_| "The iPhone stopped answering.";
        let mut phone = timeout(Duration::from_secs(120), Phone::connect(&provider)).await.map_err(silent)??;
        phone.watching = true;
        timeout(Duration::from_secs(15), phone.input()).await.map_err(silent)??;
        Ok::<_, Any>((phone, about))
    };
    let (mut phone, about) = tokio::select! { done = connect => done?, _ = stop.as_mut() => return Ok(()) };
    tokio::select! { ended = show(&mut phone, about, shared, asks) => return ended, _ = stop => {} }
    // End the stream, or the iPhone goes on sending it. Not during another run: that would end its stream too.
    if let Some(_turn) = lock(false).await? { let _ = timeout(Duration::from_secs(2), phone.finish()).await; }
    Ok(())
}

async fn show(phone: &mut Phone, (name, model): (String, String), shared: &Shared, asks: &mut mpsc::Receiver<Ask>) -> Result<(), Any> {
    let screen = image::load_from_memory(&phone.screenshot().await?)?;
    let input = phone.input().await?;
    let (video, audio, ssrc, (width, height)) = (input.video.clone(), input.audio.clone(), input.ssrc, input.size);
    let sideways = screen.width() > screen.height();
    *shared.info.lock().unwrap() = json!({"device": name, "model": model, "width": width, "height": height,
        "scale": screen.width().max(screen.height()) as f64 / width.max(height) as f64,
        "orientation": if sideways { "landscape" } else { "portrait" }, "codec": null, "format": "avcc"});
    eprintln!("Showing {name}.");
    let mut frames = h264::Depacketizer::default();
    let (mut sender, mut wanted, mut asked) = (None, true, Instant::now());
    let mut request = 0u8; // the iPhone may take one with the number of the last as a repeat, and ignore it
    let mut finger: Option<File> = None; // the lock, while a finger is down
    // A mouse can move 8000 times a second: only its newest place goes to the iPhone, 120 times a second.
    let (mut moved, mut sent) = (None, Instant::now());
    let (mut pictured, mut heard) = (Instant::now(), Instant::now());
    let speakers = sound::start();
    // What a viewer reports to the iPhone. Without it the encoder drifts from the decoder: smeared pictures, and streams that stop.
    let (mut base, mut newest, mut count) = (None, 0u16, 0u16);
    let (mut reported, mut lively) = (Instant::now(), Instant::now());
    loop {
        tokio::select! {
            // A still screen soon sends no pictures, only a heartbeat every second: without that the stream is gone,
            // also when another run ends: it stops every stream.
            _ = sleep_until(heard + Duration::from_secs(3)) => return Err("The screen stream stopped.".into()),
            Ok(packet) = audio.recv() => if shared.sound.load(Ordering::Relaxed) && shared.frames.receiver_count() > 0
                && !is_rtcp(&packet.data) && let Some(rtp) = RtpPacket::parse(&packet.data) { let _ = speakers.try_send(rtp.payload.to_vec()); },
            packet = video.recv() => {
                let packet = packet?;
                heard = Instant::now();
                sender = Some(packet.source_port);
                let rtp = (packet.data.len() >= 12 && !is_rtcp(&packet.data)).then(|| &packet.data[..]);
                if let Some(p) = rtp {
                    let sequence = u16::from_be_bytes([p[2], p[3]]);
                    newest = sequence.wrapping_sub(*base.get_or_insert(sequence));
                }
                let now = shared.start.elapsed().as_micros() as u64;
                match frames.push(&packet.data) {
                    Some(h264::Out::Config(config)) => {
                        shared.info.lock().unwrap()["codec"] = json!(format!("avc1.{:02x}{:02x}{:02x}", config[1], config[2], config[3]));
                        let message = message(CONFIG, now, &config);
                        *shared.config.lock().unwrap() = Some(message.clone());
                        let _ = shared.frames.send(message);
                    }
                    Some(h264::Out::Frame { key, data }) => {
                        pictured = Instant::now();
                        count = count.wrapping_add(1);
                        wanted &= !key;
                        let _ = shared.frames.send(message(if key { KEY } else { DELTA }, now, &data));
                        if let Some(p) = rtp { report(&video, packet.source_port, build_frame_ack(ssrc, u32::from_be_bytes([p[4], p[5], p[6], p[7]]))).await?; }
                    }
                    None => wanted |= frames.waiting(),
                }
            }
            _ = shared.keyframe.notified() => wanted = true,
            _ = sleep_until(sent + Duration::from_micros(8300)), if moved.is_some() => {
                if finger.is_some() { touch(phone, moved.take().unwrap(), true, sideways).await?; }
                (moved, sent) = (None, Instant::now());
            }
            Some(ask) = asks.recv() => match ask {
                Ask::Touch { touching: true, at, first: false } => moved = Some(at),
                Ask::Touch { touching, at, first } => {
                    moved = None;
                    if first && finger.is_none() {
                        finger = lock(false).await?;
                        if finger.is_some() { phone.wake().await?; }
                    }
                    if finger.is_some() {
                        touch(phone, at, touching, sideways).await?;
                        if !touching { finger = None; }
                    }
                }
                Ask::Text(text) => if lock(false).await?.is_some() { phone.run(Command::Paste(text)).await? },
                Ask::Key(name) => if lock(false).await?.is_some() { phone.run(Command::parse(name)?).await? },
                Ask::Shot(reply) => { let _ = reply.send(phone.screenshot().await.map_err(|e| e.to_string())); (pictured, heard) = (Instant::now(), Instant::now()); }
            },
        }
        if let Some(port) = sender && reported.elapsed() >= Duration::from_millis(50) {
            reported = Instant::now();
            report(&video, port, build_rctl(ssrc, shared.start.elapsed().as_millis() as u16, count, newest)).await?;
            if lively.elapsed() >= Duration::from_secs(1) {
                lively = Instant::now();
                report(&video, port, build_liveness(ssrc, "xide", &[])).await?;
            }
        }
        // Someone waits for a picture while the screen is still: the iPhone ignores requests then, only a new stream sends one.
        if wanted && pictured.elapsed() > Duration::from_millis(1500) { return Err("A still screen: starting the stream again for a picture.".into()); }
        // A new viewer, or a lost packet: the picture can only start again at a key frame. The iPhone ignores some requests,
        // so ask until one comes.
        if let Some(port) = sender && wanted && asked.elapsed() > Duration::from_millis(300) {
            report(&video, port, build_keyframe_request(ssrc, "xide", ssrc, &[], request)).await?;
            request = request.wrapping_add(1);
            asked = Instant::now();
        }
    }
}

async fn report(video: &UdpSocketHandle, port: u16, packet: Vec<u8>) -> Result<(), Any> {
    Ok(timeout(Duration::from_secs(2), video.send_to(port, packet)).await.map_err(|_| "The iPhone stopped answering.")??)
}

async fn touch(phone: &mut Phone, at: Point, touching: bool, sideways: bool) -> Result<(), Any> {
    let at = upright(at, sideways);
    let contact = TouchscreenContact { identity: 0, touching, x: at.raw_x(), y: at.raw_y() };
    Ok(phone.input().await?.touch.send_multitouch(&[contact], None).await?)
}

fn message(kind: u8, micros: u64, payload: &[u8]) -> Message {
    let mut m = Vec::with_capacity(9 + payload.len());
    m.push(kind);
    m.extend_from_slice(&micros.to_be_bytes());
    m.extend_from_slice(payload);
    Arc::new(m)
}

async fn client(socket: TcpStream, shared: &Shared) -> Result<(), Any> {
    let (reader, mut writer) = socket.into_split();
    let mut reader = BufReader::new(reader);
    let mut head = Vec::new();
    loop {
        let mut line = String::new();
        if reader.read_line(&mut line).await? == 0 || head.len() > 100 { return Ok(()); }
        if line.trim().is_empty() { break; }
        head.push(line.trim().to_string());
    }
    let path = head[0].split(' ').nth(1).unwrap_or("").to_string();
    let header = |name: &str| head.iter().skip(1).find_map(|h| h.split_once(':').filter(|(k, _)| k.eq_ignore_ascii_case(name)).map(|(_, v)| v.trim().to_string()));
    // Every web page in a browser can reach 127.0.0.1, and says where it is from: none of them may touch the iPhone.
    if header("origin").is_some() { return reply(&mut writer, "403 Forbidden", "text/plain", b"Not for web pages.").await; }
    if let Some(key) = header("sec-websocket-key") {
        let accept = base64::engine::general_purpose::STANDARD.encode(Sha1::digest(format!("{key}258EAFA5-E914-47DA-95CA-C5AB0DC85B11")));
        writer.write_all(format!("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {accept}\r\n\r\n").as_bytes()).await?;
        return match path.as_str() { "/screen" => screen(reader, writer, shared).await, "/input" => input(reader, shared).await, _ => Ok(()) };
    }
    match path.as_str() {
        "/" => { let info = shared.info.lock().unwrap().to_string(); reply(&mut writer, "200 OK", "application/json", info.as_bytes()).await }
        "/shot" => {
            let (ask, answer) = oneshot::channel();
            shared.asks.send(Ask::Shot(ask)).await?;
            match timeout(Duration::from_secs(15), answer).await {
                Ok(Ok(Ok(png))) => reply(&mut writer, "200 OK", "image/png", &png).await,
                Ok(Ok(Err(e))) => reply(&mut writer, "503 Service Unavailable", "text/plain", e.as_bytes()).await,
                _ => reply(&mut writer, "503 Service Unavailable", "text/plain", b"The iPhone is busy or not connected.").await,
            }
        }
        _ => reply(&mut writer, "404 Not Found", "text/plain", b"Not found.").await,
    }
}

async fn reply(w: &mut (impl AsyncWrite + Unpin), status: &str, kind: &str, body: &[u8]) -> Result<(), Any> {
    w.write_all(format!("HTTP/1.1 {status}\r\nContent-Type: {kind}\r\nContent-Length: {}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n", body.len()).as_bytes()).await?;
    Ok(w.write_all(body).await?)
}

async fn screen(mut reader: impl AsyncRead + Unpin + Send + 'static, mut writer: impl AsyncWrite + Unpin, shared: &Shared) -> Result<(), Any> {
    let mut frames = shared.frames.subscribe();
    let config = shared.config.lock().unwrap().clone();
    if let Some(config) = config { send(&mut writer, 2, &config).await?; }
    shared.keyframe.notify_one();
    let mut closed = tokio::spawn(async move { while let Ok(Some(_)) = read(&mut reader).await {} });
    let mut started = false; // a decoder can only start at a key frame
    loop {
        tokio::select! {
            message = frames.recv() => match message {
                Ok(m) => {
                    started |= m[0] == KEY;
                    if started || m[0] == CONFIG { send(&mut writer, 2, &m).await?; }
                }
                // Too slow to keep up: skip ahead to the next key frame rather than fall behind.
                Err(broadcast::error::RecvError::Lagged(_)) => { started = false; shared.keyframe.notify_one(); }
                Err(_) => return Ok(()),
            },
            _ = &mut closed => return Ok(()),
        }
    }
}

async fn input(mut reader: impl AsyncRead + Unpin, shared: &Shared) -> Result<(), Any> {
    let mut down: Option<Point> = None;
    while let Some((opcode, data)) = read(&mut reader).await? {
        if opcode != 1 { continue; }
        let Ok(m) = serde_json::from_slice::<Value>(&data) else { continue };
        let at = Point::new(m["x"].as_f64().unwrap_or(0.0), m["y"].as_f64().unwrap_or(0.0));
        let ask = match m["t"].as_str().unwrap_or("") {
            t @ ("down" | "move" | "up") => {
                let first = t == "down" && down.is_none();
                down = (t != "up").then_some(at);
                Ask::Touch { touching: t != "up", at, first }
            }
            "sound" => { shared.sound.store(m["on"] == true, Ordering::Relaxed); continue }
            "text" => Ask::Text(m["s"].as_str().unwrap_or("").into()),
            "key" => Ask::Key(match m["k"].as_str().unwrap_or("") { "home" => "home", "lock" => "lock", "volup" => "volume-up", "voldown" => "volume-down",
                "return" => "key return", "backspace" => "key backspace", "tab" => "key tab", "esc" => "key esc",
                "left" => "key left", "right" => "key right", "up" => "key up", "down" => "key down", _ => continue }),
            _ => continue,
        };
        shared.asks.send(ask).await?;
    }
    // Gone with a finger still down: lift it.
    if let Some(at) = down { shared.asks.send(Ask::Touch { touching: false, at, first: false }).await?; }
    Ok(())
}

/// One WebSocket message: its opcode and data, or None once the other side closes.
async fn read(r: &mut (impl AsyncRead + Unpin)) -> io::Result<Option<(u8, Vec<u8>)>> {
    let mut head = [0; 2];
    if r.read_exact(&mut head).await.is_err() { return Ok(None); }
    let size = match head[1] & 0x7f { 126 => r.read_u16().await? as u64, 127 => r.read_u64().await?, n => n as u64 };
    if size > 1 << 20 { return Err(io::ErrorKind::InvalidData.into()); }
    let mut mask = [0; 4];
    if head[1] & 0x80 != 0 { r.read_exact(&mut mask).await?; }
    let mut data = vec![0; size as usize];
    r.read_exact(&mut data).await?;
    data.iter_mut().enumerate().for_each(|(i, b)| *b ^= mask[i % 4]);
    Ok((head[0] & 0x0f != 8).then_some((head[0] & 0x0f, data)))
}

async fn send(w: &mut (impl AsyncWrite + Unpin), opcode: u8, data: &[u8]) -> io::Result<()> {
    let mut head = vec![0x80 | opcode];
    match data.len() {
        n if n < 126 => head.push(n as u8),
        n if n < 65536 => { head.push(126); head.extend_from_slice(&(n as u16).to_be_bytes()); }
        n => { head.push(127); head.extend_from_slice(&(n as u64).to_be_bytes()); }
    }
    w.write_all(&head).await?;
    w.write_all(data).await
}
