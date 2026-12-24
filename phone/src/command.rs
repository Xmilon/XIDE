//! Turns text like "scroll down 0.5" into what the fingers do.

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Point { pub x: f64, pub y: f64 }

impl Point {
    /// 0 0 is the top left corner and 1 1 the bottom right. Anything outside lands on the edge.
    pub fn new(x: f64, y: f64) -> Self { Self { x: x.clamp(0.0, 1.0), y: y.clamp(0.0, 1.0) } }
    pub fn toward(self, to: Self, way: f64) -> Self { Self::new(self.x + (to.x - self.x) * way, self.y + (to.y - self.y) * way) }
    pub fn raw_x(self) -> u16 { (self.x * 65535.0).round() as u16 }
    pub fn raw_y(self) -> u16 { (self.y * 65535.0).round() as u16 }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Direction { Up, Down, Left, Right }

#[derive(Clone, Debug, PartialEq)]
pub enum Target {
    At(Point),
    /// Text on the screen, and which one from the top if it is there more than once.
    Text(String, Option<usize>),
}

#[derive(Debug, PartialEq)]
pub enum Command {
    Tap(Target),
    Double(Point),
    Hold(Target, f64),
    See,
    Where,
    Tree,
    Until(String),
    /// With `grab`, presses that long first, to pick something up.
    Drag { from: Point, to: Point, seconds: f64, grab: f64 },
    Scroll { at: Point, direction: Direction, amount: f64 },
    Flick { at: Point, direction: Direction },
    Pinch { at: Point, spread: bool },
    /// Keys to press together, the last one being the main key. HID usage numbers.
    Keys(Vec<Vec<u16>>),
    Paste(String),
    /// Usage, seconds, times.
    Button(u64, f64, u32),
    Open(String),
    Shot(String),
    Still(f64),
    Wait(f64),
    /// Limits the commands after it to some apps (guard.rs): true for the whole phone except private apps that are not named.
    Guard(bool, Vec<String>),
}

/// Longer ones are split: a finger only has so much screen.
pub const LONGEST_SCROLL: f64 = 0.6;
const SHIFT: u16 = 0xE1;
pub const COMMAND: u16 = 0xE3;

/// The finger moves against the direction in which the page should go.
pub fn scroll_stroke(at: Point, direction: Direction, amount: f64) -> (Point, Point) {
    let half = amount / 2.0;
    let (dx, dy) = match direction {
        Direction::Down => (0.0, half),
        Direction::Up => (0.0, -half),
        Direction::Right => (half, 0.0),
        Direction::Left => (-half, 0.0),
    };
    // Keep away from the edges, where iOS has its own gestures.
    let inside = |v: f64, reach: f64| v.clamp(0.08 + reach.abs(), 0.92 - reach.abs());
    let (x, y) = (inside(at.x, dx), inside(at.y, dy));
    (Point::new(x + dx, y + dy), Point::new(x - dx, y - dy))
}

impl Command {
    pub fn parse(line: &str) -> Result<Self, String> {
        let line = line.trim();
        let (name, rest) = line.split_once(char::is_whitespace).unwrap_or((line, ""));
        let mut words = rest.split_whitespace().collect::<Vec<_>>();
        let command = match name {
            "type" if !rest.is_empty() => return Ok(Self::Keys(rest.chars().map(key_for).collect::<Result<_, _>>()?)),
            "paste" if !rest.is_empty() => return Ok(Self::Paste(rest.to_string())),
            "key" if !rest.is_empty() => return Ok(Self::Keys(words.into_iter().map(chord).collect::<Result<_, _>>()?)),
            "tap" | "hold" if is_text(&words) => {
                let target = text_target(rest)?;
                return Ok(if name == "tap" { Self::Tap(target) } else { Self::Hold(target, 0.8) });
            }
            "until" if !rest.trim().is_empty() => return Ok(Self::Until(rest.trim().into())),
            "only" | "careful" if name == "careful" || !words.is_empty() => Self::Guard(name == "careful", std::mem::take(&mut words).into_iter().map(String::from).collect()),
            "see" => Self::See,
            "where" => Self::Where,
            "tree" => Self::Tree,
            "tap" => Self::Tap(Target::At(point(&mut words)?)),
            "double" => Self::Double(point(&mut words)?),
            "hold" => Self::Hold(Target::At(point(&mut words)?), amount(&mut words, 0.8)?),
            "drag" => Self::Drag { from: point(&mut words)?, to: point(&mut words)?, seconds: amount(&mut words, 0.5)?, grab: 0.0 },
            "move" => Self::Drag { from: point(&mut words)?, to: point(&mut words)?, seconds: amount(&mut words, 0.7)?, grab: 0.7 },
            "scroll" => Self::Scroll { direction: direction(&mut words)?, amount: amount(&mut words, 0.5)?, at: point_or_center(&mut words)? },
            "flick" => Self::Flick { direction: direction(&mut words)?, at: point_or_center(&mut words)? },
            "pinch" => {
                let spread = match words.first() { Some(&"out") => true, Some(&"in") => false, _ => return Err("say in or out".into()) };
                words.remove(0);
                Self::Pinch { spread, at: point_or_center(&mut words)? }
            }
            // iOS ignores a computer's swipe from the left edge, but the back button is always in the same place.
            "back" => Self::Tap(Target::At(Point::new(0.095, 0.087))),
            "notifications" => Self::Drag { from: Point::new(0.2, 0.0), to: Point::new(0.2, 0.75), seconds: 0.3, grab: 0.0 },
            "controls" => Self::Drag { from: Point::new(0.95, 0.0), to: Point::new(0.95, 0.6), seconds: 0.3, grab: 0.0 },
            "home" => Self::Button(0x40, 0.08, 1),
            "switcher" => Self::Button(0x40, 0.08, 2),
            "lock" => Self::Button(0x30, 0.2, 1),
            "volume-up" => Self::Button(0xE9, 0.08, 1),
            "volume-down" => Self::Button(0xEA, 0.08, 1),
            "open" if !words.is_empty() => Self::Open(words.remove(0).to_string()),
            "shot" if !words.is_empty() => Self::Shot(words.remove(0).to_string()),
            "still" => Self::Still(amount(&mut words, 8.0)?),
            "wait" => Self::Wait(amount(&mut words, 1.0)?),
            _ => return Err("unknown or incomplete command".into()),
        };
        if words.is_empty() { Ok(command) } else { Err(format!("did not expect \"{}\"", words.join(" "))) }
    }
}

fn is_text(words: &[&str]) -> bool { words.iter().any(|w| w.parse::<f64>().is_err()) }

/// Notes, or Apps #2 for the second one from the top.
fn text_target(text: &str) -> Result<Target, String> {
    let text = text.trim();
    let (name, which) = match text.rsplit_once(" #") {
        Some((name, n)) => (name.trim(), Some(n.parse::<usize>().ok().filter(|n| *n > 0).ok_or("write #1, #2 and so on")?)),
        None => (text, None),
    };
    if name.chars().any(char::is_alphanumeric) { Ok(Target::Text(name.into(), which)) } else { Err("that text has no letters".into()) }
}

fn number(words: &mut Vec<&str>) -> Result<f64, String> {
    if words.is_empty() { return Err("a number is missing".into()); }
    let word = words.remove(0);
    word.parse::<f64>().ok().filter(|n| n.is_finite() && *n >= 0.0).ok_or(format!("\"{word}\" is not a positive number"))
}
/// Seconds, or parts of a screen.
fn amount(words: &mut Vec<&str>, default: f64) -> Result<f64, String> {
    if words.is_empty() { return Ok(default); }
    let amount = number(words)?;
    if (0.01..=60.0).contains(&amount) { Ok(amount) } else { Err(format!("{amount} is not between 0.01 and 60")) }
}
fn point(words: &mut Vec<&str>) -> Result<Point, String> {
    let (x, y) = (number(words)?, number(words)?);
    if x > 1.0 || y > 1.0 { return Err("positions go from 0 to 1".into()); }
    Ok(Point::new(x, y))
}
fn point_or_center(words: &mut Vec<&str>) -> Result<Point, String> { if words.is_empty() { Ok(Point::new(0.5, 0.5)) } else { point(words) } }

fn direction(words: &mut Vec<&str>) -> Result<Direction, String> {
    let direction = match words.first() {
        Some(&"up") => Direction::Up,
        Some(&"down") => Direction::Down,
        Some(&"left") => Direction::Left,
        Some(&"right") => Direction::Right,
        _ => return Err("say up, down, left or right".into()),
    };
    words.remove(0);
    Ok(direction)
}

/// For a US keyboard, which iOS assumes for a new one.
fn key_for(c: char) -> Result<Vec<u16>, String> {
    const NUMBERS: &str = "1234567890";
    const ABOVE_NUMBERS: &str = "!@#$%^&*()";
    const SYMBOLS: [(char, char, u16); 11] = [('-', '_', 0x2D), ('=', '+', 0x2E), ('[', '{', 0x2F), (']', '}', 0x30), ('\\', '|', 0x31), (';', ':', 0x33),
        ('\'', '"', 0x34), ('`', '~', 0x35), (',', '<', 0x36), ('.', '>', 0x37), ('/', '?', 0x38)];
    match c {
        'a'..='z' => return Ok(vec![4 + c as u16 - 'a' as u16]),
        'A'..='Z' => return Ok(vec![SHIFT, 4 + c as u16 - 'A' as u16]),
        ' ' => return Ok(vec![0x2C]),
        _ => {}
    }
    if let Some(i) = NUMBERS.find(c) { return Ok(vec![0x1E + i as u16]); }
    if let Some(i) = ABOVE_NUMBERS.find(c) { return Ok(vec![SHIFT, 0x1E + i as u16]); }
    for (low, high, usage) in SYMBOLS {
        if c == low { return Ok(vec![usage]); }
        if c == high { return Ok(vec![SHIFT, usage]); }
    }
    Err(format!("there is no key for \"{c}\"; use paste instead"))
}

/// return, or with modifiers: cmd+shift+z
fn chord(text: &str) -> Result<Vec<u16>, String> {
    text.split('+').map(|key| Ok(match key {
        "cmd" => COMMAND,
        "shift" => SHIFT,
        "ctrl" => 0xE0,
        "alt" => 0xE2,
        "return" => 0x28,
        "esc" => 0x29,
        "backspace" => 0x2A,
        "tab" => 0x2B,
        "space" => 0x2C,
        "right" => 0x4F,
        "left" => 0x50,
        "down" => 0x51,
        "up" => 0x52,
        _ => {
            let mut letters = key.chars();
            match (letters.next(), letters.next()) {
                (Some(c @ ('a'..='z' | '0'..='9')), None) => key_for(c)?[0],
                _ => return Err(format!("unknown key \"{key}\"")),
            }
        }
    })).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_commands() {
        assert_eq!(Command::parse("tap 0.5 .25"), Ok(Command::Tap(Target::At(Point { x: 0.5, y: 0.25 }))));
        assert_eq!(Command::parse("tap Time left"), Ok(Command::Tap(Target::Text("Time left".into(), None))));
        assert_eq!(Command::parse("hold Apps #2"), Ok(Command::Hold(Target::Text("Apps".into(), Some(2)), 0.8)));
        assert_eq!((Command::parse("where"), Command::parse("tree")), (Ok(Command::Where), Ok(Command::Tree)));
        assert_eq!(Command::parse("only a.b c.d"), Ok(Command::Guard(false, vec!["a.b".into(), "c.d".into()])));
        assert_eq!(Command::parse("careful"), Ok(Command::Guard(true, vec![])));
        assert!(Command::parse("only").is_err());
        assert_eq!(Command::parse("until Open apps"), Ok(Command::Until("Open apps".into())));
        assert_eq!(Command::parse(" scroll down "), Ok(Command::Scroll { at: Point::new(0.5, 0.5), direction: Direction::Down, amount: 0.5 }));
        assert_eq!(Command::parse("type Hi!"), Ok(Command::Keys(vec![vec![SHIFT, 0x0B], vec![0x0C], vec![SHIFT, 0x1E]])));
        assert_eq!(Command::parse("key cmd+a backspace"), Ok(Command::Keys(vec![vec![COMMAND, 4], vec![0x2A]])));
        assert_eq!(Command::parse("paste caffè; ok"), Ok(Command::Paste("caffè; ok".into())));
    }

    #[test]
    fn refuses_mistakes() {
        for line in ["", "tap", "tap 0.5", "tap 2 2", "tap -", "tap Apps #0", "until", "see all", "tap -1 0", "tap 0 0 0", "tap nan 0", "scroll sideways", "pinch", "shot", "type", "type è", "key foo", "wait 1000", "fly"] {
            assert!(Command::parse(line).is_err(), "{line}");
        }
    }

    #[test]
    fn scrolling_stays_clear_of_the_edges() {
        for direction in [Direction::Up, Direction::Down, Direction::Left, Direction::Right] {
            for at in [Point::new(0.0, 0.0), Point::new(1.0, 1.0), Point::new(0.5, 0.5)] {
                let (from, to) = scroll_stroke(at, direction, LONGEST_SCROLL);
                for p in [from, to] { assert!(p.x > 0.07 && p.x < 0.93 && p.y > 0.07 && p.y < 0.93, "{direction:?} {at:?} {p:?}"); }
                assert!(((from.x - to.x).abs() + (from.y - to.y).abs() - LONGEST_SCROLL).abs() < 1e-9);
            }
        }
        let (from, to) = scroll_stroke(Point::new(0.5, 0.5), Direction::Down, 0.4);
        assert!(from.y > to.y); // the finger goes up to see what is further down
    }
}
