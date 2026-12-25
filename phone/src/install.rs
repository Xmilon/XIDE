//! xide-phone install: puts a signed app on the iPhone. xtool does this on Linux; Windows has no xtool.
//! "[Copying]", then "[Installing] <percent>%". What iOS says when it refuses the app goes to the errors.

use crate::{control::Any, launcher::pack};
use idevice::utils::installation::install_bytes_with_callback;
use std::path::Path;

/// The package to send: an .ipa as it is, an app's folder as an .ipa.
async fn package(app: &Path) -> Result<Vec<u8>, Any> {
    if !app.is_dir() { return Ok(tokio::fs::read(app).await?); }
    if !app.join("embedded.mobileprovision").is_file() { return Err("The app is not signed for an iPhone.".into()); }
    pack(app).await
}

pub async fn run(udid: &str, app: &str) -> Result<(), Any> {
    let bytes = package(Path::new(app)).await?;
    let provider = crate::provider(udid).await?;
    println!("[Copying]");
    install_bytes_with_callback(&provider, bytes, None, |(done, _)| async move { println!("[Installing] {done}%") }, ()).await?;
    Ok(())
}

#[tokio::test]
async fn takes_an_ipa_or_a_signed_app() {
    let folder = std::env::temp_dir().join(format!("xide-install-{}", std::process::id()));
    let app = folder.join("A.app");
    std::fs::create_dir_all(&app).unwrap();
    std::fs::write(app.join("Info.plist"), "x").unwrap();
    std::fs::write(folder.join("a.ipa"), "zip").unwrap();
    assert_eq!(package(&folder.join("a.ipa")).await.unwrap(), b"zip");
    assert!(package(&app).await.is_err());
    std::fs::write(app.join("embedded.mobileprovision"), "p").unwrap();
    assert!(package(&app).await.unwrap().starts_with(b"PK"));
    std::fs::remove_dir_all(folder).unwrap();
}
