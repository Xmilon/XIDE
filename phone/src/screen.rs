//! Reads the text on a screenshot with its position, so commands can name what they tap. Runs tesseract on this computer.

use crate::command::Point;
use image::{DynamicImage, GrayImage, ImageFormat, Luma, imageops};
use std::{error::Error, io::Cursor, process::Stdio};
use tokio::{io::AsyncWriteExt, process::Command};

#[derive(Clone, Debug, PartialEq)]
pub struct Word { pub text: String, pub sure: f64, pub left: f64, pub top: f64, pub right: f64, pub bottom: f64 }

pub type Line = Vec<Word>;

pub fn text(line: &[Word]) -> String { line.iter().map(|w| w.text.as_str()).collect::<Vec<_>>().join(" ") }

pub fn center(words: &[Word]) -> Point {
    let (first, last) = (&words[0], &words[words.len() - 1]);
    Point::new((first.left + last.right) / 2.0, words.iter().map(|w| w.top + w.bottom).sum::<f64>() / 2.0 / words.len() as f64)
}

/// Two readings at once, because each misses some text: plain gray misses colored text on a similar background,
/// and the difference from the surroundings misses labels next to busy pictures.
pub async fn read(png: &[u8]) -> Result<Vec<Line>, Box<dyn Error>> {
    let picture = image::load_from_memory(png)?.to_rgb8();
    let sized = |part: f64| imageops::resize(&picture, (picture.width() as f64 * part) as u32, (picture.height() as f64 * part) as u32, imageops::FilterType::Triangle);
    let plain = DynamicImage::from(sized(0.5)).to_luma8();
    let colored = sized(0.66);
    let around = imageops::fast_blur(&colored, 25.0);
    let contrast = GrayImage::from_fn(colored.width(), colored.height(), |x, y| {
        let difference = colored.get_pixel(x, y).0.iter().zip(around.get_pixel(x, y).0).map(|(a, b)| a.abs_diff(b)).max().unwrap_or(0);
        Luma([255 - (f64::from(difference.saturating_sub(18)) * 2.8).min(255.0) as u8])
    });
    let (a, b) = tokio::join!(recognize(&plain), recognize(&contrast));
    Ok(merge(a?, b?))
}

async fn recognize(picture: &GrayImage) -> Result<Vec<Line>, String> {
    let mut png = Cursor::new(Vec::new());
    picture.write_to(&mut png, ImageFormat::Png).map_err(|e| e.to_string())?;
    let mut program = Command::new("tesseract").args(["-", "-", "--psm", "11", "tsv"]).env("OMP_THREAD_LIMIT", "4")
        .stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null()).kill_on_drop(true).spawn()
        .map_err(|_| "reading the screen needs tesseract with its English data; install it, or use positions")?;
    let mut input = program.stdin.take().unwrap();
    input.write_all(png.get_ref()).await.map_err(|e| e.to_string())?;
    drop(input);
    let output = program.wait_with_output().await.map_err(|e| e.to_string())?;
    if !output.status.success() { return Err("tesseract failed; is its English data installed?".into()); }
    Ok(parse(&String::from_utf8_lossy(&output.stdout), f64::from(picture.width()), f64::from(picture.height())))
}

fn parse(table: &str, width: f64, height: f64) -> Vec<Line> {
    let mut lines: Vec<(String, Line)> = Vec::new();
    for row in table.lines().skip(1) {
        let cells = row.split('\t').collect::<Vec<_>>();
        if cells.len() != 12 || cells[0] != "5" { continue; }
        let number = |i: usize| cells[i].parse::<f64>().unwrap_or(0.0);
        let (sure, text) = (number(10), cells[11].trim());
        // Icons come out as unsure scraps of punctuation.
        if sure < 40.0 || !text.chars().any(char::is_alphanumeric) { continue; }
        let word = Word { text: text.into(), sure, left: number(6) / width, top: number(7) / height, right: (number(6) + number(8)) / width, bottom: (number(7) + number(9)) / height };
        let line = cells[1..5].join(" ");
        match lines.last_mut() {
            // Columns far apart are separate things, such as two app names in a row.
            Some((name, words)) if *name == line && word.left - words[words.len() - 1].right < 0.05 => words.push(word),
            _ => lines.push((line, vec![word])),
        }
    }
    lines.into_iter().map(|(_, words)| words).collect()
}

/// Every line once, from the reading that is surer of it, top to bottom.
fn merge(a: Vec<Line>, b: Vec<Line>) -> Vec<Line> {
    let sure = |line: &Line| line.iter().map(|w| w.sure * w.text.len() as f64).sum::<f64>();
    let overlap = |a: &Line, b: &Line| {
        let (ca, cb) = (center(a), center(b));
        (ca.y - cb.y).abs() < 0.008 && a[0].left < b[b.len() - 1].right && b[0].left < a[a.len() - 1].right
    };
    let mut all = [a, b].concat();
    all.sort_by(|x, y| sure(y).total_cmp(&sure(x)));
    let mut kept: Vec<Line> = Vec::new();
    for line in all { if !kept.iter().any(|k| overlap(k, &line)) { kept.push(line); } }
    kept.sort_by(|x, y| { let (a, b) = (center(x), center(y)); ((a.y * 100.0).round(), a.x).partial_cmp(&((b.y * 100.0).round(), b.x)).unwrap() });
    kept
}

/// Ignores case, spaces, punctuation and letters that look alike.
pub fn simple(text: &str) -> String {
    text.to_lowercase().chars().filter(|c| c.is_alphanumeric()).map(|c| match c { '0' => 'o', '1' | 'l' => 'i', c => c }).collect()
}

/// Where the text is: whole lines if any match, else words within lines, such as a link in a sentence.
pub fn find(lines: &[Line], wanted: &str, whole_only: bool) -> Vec<Point> {
    let wanted = simple(wanted);
    let whole: Vec<Point> = lines.iter().filter(|l| simple(&text(l)) == wanted).map(|l| center(l)).collect();
    if !whole.is_empty() || whole_only { return whole; }
    let mut found = Vec::new();
    for line in lines {
        let mut from = 0;
        while from < line.len() {
            match (from + 1..=line.len()).find(|to| simple(&text(&line[from..*to])) == wanted) {
                Some(to) => { found.push(center(&line[from..to])); from = to; }
                None => from += 1,
            }
        }
    }
    found
}

#[cfg(test)]
mod tests {
    use super::*;

    const TABLE: &str = "level\tpage_num\tblock_num\tpar_num\tline_num\tword_num\tleft\ttop\twidth\theight\tconf\ttext
5\t1\t1\t1\t1\t1\t10\t100\t20\t10\t95\tFree
5\t1\t1\t1\t1\t2\t32\t100\t20\t10\t95\tspace
5\t1\t1\t1\t1\t3\t80\t100\t10\t10\t95\t65
5\t1\t2\t1\t1\t1\t10\t200\t10\t10\t90\ti0S
5\t1\t3\t1\t1\t1\t10\t300\t10\t10\t20\tjunk
5\t1\t4\t1\t1\t1\t10\t400\t10\t10\t90\t||";

    #[test]
    fn finds_text() {
        let lines = parse(TABLE, 100.0, 1000.0);
        assert_eq!(lines.iter().map(|l| text(l)).collect::<Vec<_>>(), ["Free space", "65", "i0S"]);
        let only = |text: &str| { let found = find(&lines, text, false); assert_eq!(found.len(), 1, "{text}"); (found[0].x * 1000.0).round() };
        assert_eq!(only("free SPACE"), 310.0);
        assert_eq!(only("space"), 420.0); // a word within a line
        assert_eq!(find(&lines, "iOS", true).len(), 1);
        assert!(find(&lines, "space", true).is_empty());
        let twice = vec![[lines[0].clone(), lines[0].clone()].concat()];
        assert_eq!(find(&twice, "free", false).len(), 2);
        assert!(find(&lines, "pace", false).is_empty() && find(&lines, "junk", false).is_empty());
    }

    #[test]
    fn merges_two_readings() {
        let lines = parse(TABLE, 100.0, 1000.0);
        let mut worse = lines.clone();
        worse[0] = vec![Word { text: "Fr".into(), sure: 50.0, ..lines[0][0].clone() }];
        assert_eq!(merge(worse, lines.clone()), lines);
    }
}
