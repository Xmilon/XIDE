// By Jackson Coxson, from idevice-tools (MIT, LICENSE-idevice.txt). Changes: no progress messages, H.264 instead of HEVC, the picture size and our SSRC.
//
// Shared helper for bringing up a CoreDevice screen media stream over the
// displayservice. Used by `screencapture` (to receive the video) and by `hid`
// (to hold open dtuhidd's authentication gate while sending touch reports — the
// RTP payload is discarded there).

use idevice::{
    ReadWrite, RsdService,
    core_device::{
        CallInfoBlob, DisplayServiceClient, build_screen_audio_offer,
        build_start_audio_parameters, build_start_video_parameters,
    },
    rsd::RsdHandshake,
    tcp::handle::{AdapterHandle, UdpSocketHandle},
};

/// `clientSupportedFeatures` is what *we* (the controller) support, NOT the
/// device's mask. Device Hub sends 140 for screen sharing; sending the device's
/// larger mask makes the negotiator produce an invalid video config.
const CLIENT_SUPPORTED_FEATURES: u64 = 140;

/// An active screen media stream and the UDP sockets the device sends RTP to.
pub struct ScreenMediaStream {
    pub client: DisplayServiceClient<Box<dyn ReadWrite>>,
    /// Audio RTP receiver socket (kept bound for the lifetime of the stream).
    pub audio_udp: UdpSocketHandle,
    /// Video RTP receiver socket — the H.264 stream.
    pub video_udp: UdpSocketHandle,
    /// Ours, as the offer told the iPhone, for RTCP feedback.
    pub ssrc: u32,
    /// Of the video, which is a little larger than the screen: H.264 counts in blocks of 16 pixels.
    pub size: (u32, u32),
}

fn picture_size(answer: &plist::Value) -> Option<(u32, u32)> {
    let config = answer.as_dictionary()?.get("connection")?.as_dictionary()?.get("streamConfig")?.as_dictionary()?;
    let number = |key| config.get(key)?.as_unsigned_integer().map(|n| n as u32);
    Some((number("CustomWidth")?, number("CustomHeight")?))
}

/// Connect the displayservice and start the audio+video screen-sharing session.
///
/// Mirrors what Device Hub does: an audio stream is started first to establish
/// the screen-sharing session, then video on the same `clientSessionID`. All
/// progress is logged to stderr. On error returns a human-readable message.
pub async fn start_screen_media_stream(
    adapter: &mut AdapterHandle,
    handshake: &mut RsdHandshake,
    display_id: i64,
) -> Result<ScreenMediaStream, String> {
    macro_rules! log {
        ($($arg:tt)*) => {{ { let _ = format!($($arg)*); }; }};
    }

    let mut client = DisplayServiceClient::connect_rsd(adapter, handshake)
        .await
        .map_err(|e| format!("no display service: {e:?}"))?;

    let audio_udp = adapter
        .bind_udp(0)
        .await
        .map_err(|e| format!("bind_udp(audio) failed: {e:?}"))?;
    let video_udp = adapter
        .bind_udp(0)
        .await
        .map_err(|e| format!("bind_udp(video) failed: {e:?}"))?;
    let receiver_ip = adapter.host_ip().to_string();
    let audio_receiver_port = audio_udp.local_port();
    let receiver_port = video_udp.local_port();
    // The device is the sender; the host (controller) assigns its endpoint too.
    let sender_ip = adapter.peer_ip().to_string();
    log!("video receiver = {receiver_ip}:{receiver_port}, sender = {sender_ip}");

    // VCCallInfoBlob describing this (host) endpoint. The string values mirror a
    // captured Device Hub offer the device accepted.
    let call_info = CallInfoBlob {
        call_id: 0,
        client_version: 1,
        device_type: "Mac17,7".into(),
        framework_version: "2205.3.1".into(),
        os_version: "25F71".into(),
        device_name: None,
        audio_device_uid: None,
    };

    // The screen-sharing session is keyed by clientSessionID; both the audio and
    // video streams share it.
    let client_session_id = uuid::Uuid::new_v4();

    // Start the audio stream first to establish the screen-sharing session.
    let audio_call_id = uuid::Uuid::new_v4().to_string().to_uppercase();
    let audio_offer = build_screen_audio_offer(&audio_call_id, &call_info)
        .map_err(|e| format!("audio offer build failed: {e:?}"))?;
    let audio_params = build_start_audio_parameters(
        &receiver_ip,
        audio_receiver_port,
        &sender_ip,
        50000,
        audio_offer,
        CLIENT_SUPPORTED_FEATURES,
        client_session_id,
    );
    client
        .start_media_stream(audio_params)
        .await
        .map_err(|e| format!("audio startMediaStream failed: {e:?}"))?;
    log!("audio stream started (session {client_session_id})");

    // Start the video stream on the same session.
    let call_id = uuid::Uuid::new_v4().to_string().to_uppercase();
    // SSRC declared in the offer (field 5.1); must match the RTCP sender SSRC if
    // sending feedback. This tool doesn't send RTCP, so any value works.
    let our_ssrc = uuid::Uuid::new_v4().as_u128() as u32;
    let offer = h264_offer(&call_id, &call_info, our_ssrc).map_err(|e| format!("video offer build failed: {e:?}"))?;
    let params = build_start_video_parameters(
        &receiver_ip,
        receiver_port,
        &sender_ip,
        50001,
        offer,
        CLIENT_SUPPORTED_FEATURES,
        display_id,
        client_session_id,
    );
    let answer = client
        .start_media_stream(params)
        .await
        .map_err(|e| format!("video startMediaStream failed: {e:?}"))?;
    log!("video stream started (session {client_session_id})");
    if let Ok(path) = std::env::var("DEVICEHUB_DUMP_ANSWER") {
        let mut buf = Vec::new();
        if plist::to_writer_binary(&mut buf, &answer).is_ok() {
            std::fs::write(&path, &buf).ok();
            log!("wrote negotiation answer ({} bytes) to {path}", buf.len());
        }
    }

    Ok(ScreenMediaStream {
        client,
        audio_udp,
        video_udp,
        ssrc: our_ssrc,
        size: picture_size(&answer).ok_or("the iPhone did not say the picture size")?,
    })
}

/// idevice's build_screen_video_offer with only H.264 in it: browsers decode H.264 everywhere, HEVC only with some graphics cards.
fn h264_offer(call_id: &str, call_info: &CallInfoBlob, ssrc: u32) -> Result<Vec<u8>, String> {
    fn varint(out: &mut Vec<u8>, mut v: u64) {
        while v >= 0x80 { out.push(v as u8 | 0x80); v >>= 7; }
        out.push(v as u8);
    }
    fn int(out: &mut Vec<u8>, field: u64, v: u64) { varint(out, field << 3); varint(out, v); }
    fn bytes(out: &mut Vec<u8>, field: u64, b: &[u8]) { varint(out, field << 3 | 2); varint(out, b.len() as u64); out.extend_from_slice(b); }
    let format = |variant| { let mut m = Vec::new(); for (f, v) in [(1, 1), (2, variant), (3, 0xc3c3), (4, 0)] { int(&mut m, f, v); } m };
    let mut codec = Vec::new();
    int(&mut codec, 1, 123); // RTP payload type of H.264
    for variant in [1, 2, 1, 2] { bytes(&mut codec, 2, &format(variant)); }
    bytes(&mut codec, 3, b"FLS;SW:1;");
    int(&mut codec, 4, 1);
    let mut screen = Vec::new();
    int(&mut screen, 1, ssrc as u64);
    int(&mut screen, 2, 0);
    bytes(&mut screen, 3, &codec);
    for (f, v) in [(7, 1), (8, 63), (12, 1)] { int(&mut screen, f, v); }
    let mut blob = Vec::new();
    int(&mut blob, 1, 1);
    int(&mut blob, 2, 1);
    bytes(&mut blob, 5, &screen);
    bytes(&mut blob, 6, b"Viceroy 1.7.0");
    int(&mut blob, 8, 0);
    let ladder: [(u64, u64, Option<u64>); 10] = [(0, 20_000_000, Some(0x18000)), (4074, 0, Some(0x4000)), (0, 60_000_000, Some(0x40000)), (0, 40_000_000, Some(0x3000)), (16, 4100, None),
        (0, 6_000_000, Some(0x20000)), (4, 6500, None), (0, 100_000_000, Some(0x100000)), (1, 299, None), (0, 75_000_000, Some(0x80000))];
    for (id, value, flags) in ladder {
        let mut m = Vec::new();
        int(&mut m, 1, id);
        int(&mut m, 2, value);
        if let Some(f) = flags { int(&mut m, 3, f); }
        bytes(&mut blob, 9, &m);
    }
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default();
    int(&mut blob, 13, (now.as_secs() + 2_208_988_800) << 32 | ((now.subsec_nanos() as u64) << 32) / 1_000_000_000);
    for (f, v) in [(14, 2), (16, 0), (18, 1)] { int(&mut blob, f, v); }
    let mut zipped = flate2::write::ZlibEncoder::new(Vec::new(), flate2::Compression::default());
    std::io::Write::write_all(&mut zipped, &blob).map_err(|e| e.to_string())?;
    let mut offer = plist::Dictionary::new();
    offer.insert("avcMediaStreamOptionCallID".into(), call_id.into());
    offer.insert("avcMediaStreamNegotiatorMediaBlob".into(), plist::Value::Data(zipped.finish().map_err(|e| e.to_string())?));
    offer.insert("avcMediaStreamNegotiatorMode".into(), 5.into());
    offer.insert("avcMediaStreamOptionRemoteEndpointInfo".into(), plist::Value::Data(call_info.encode()));
    let mut out = Vec::new();
    plist::to_writer_binary(&mut out, &plist::Value::Dictionary(offer)).map_err(|e| e.to_string())?;
    Ok(out)
}
