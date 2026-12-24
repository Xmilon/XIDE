//! What iOS itself says about the screen, instead of a picture: the app in front, the Home Screen page and its icons, and the labels
//! of the app. The accessibility service of Xcode's Accessibility Inspector answers without moving its focus or touching anything.
//! It has no positions, so taps still need the picture (screen.rs); on the Home Screen the icons take the place of the labels read.

use crate::{command::Point, control::{Any, Phone, Stream}, screen::{self, Line, Word, simple}};
use idevice::{Idevice, RsdService, dvt::{device_info::DeviceInfoClient, message::AuxValue, remote_server::RemoteServerClient}, springboardservices::SpringBoardServicesClient};
use plist::{Dictionary, Value};
use std::{collections::{HashMap, HashSet}, mem::take, time::Duration};
use tokio::time::{Instant, timeout};

const SERVICE: &str = "com.apple.accessibility.axAuditDaemon.remoteserver.shim.remote";

/// Names an element for iOS: 4 bytes of process ID, then which one in that process.
type Id = Vec<u8>;

pub struct Front {
    pub name: String,
    /// An app in a helper process of XLauncher.
    pub inside: bool,
    /// The Home Screen, but also the lock screen, the app switcher, Control Center and system alerts.
    pub system: bool,
    /// The first thing on the screen, by its identifier or else its label.
    pub first: String,
    start: Id,
    /// The program's file on the iPhone.
    pub path: String,
}

#[derive(Debug, PartialEq)]
pub struct Page { pub number: usize, pub of: usize, icons: Vec<String>, dock: Vec<String> }

struct Inspector(RemoteServerClient<Stream>);

impl Inspector {
    /// The service can accept a connection and then say nothing, for good, after a client that was killed.
    async fn connect(phone: &mut Phone) -> Result<Self, Any> {
        timeout(Duration::from_secs(8), Self::greet(phone)).await.map_err(|_| "the accessibility service does not answer; restarting the iPhone may help")?
    }

    async fn greet(phone: &mut Phone) -> Result<Self, Any> {
        let port = phone.services.services.get(SERVICE).ok_or("the iPhone has no accessibility service; load the developer image")?.port;
        let mut service = Idevice::new(Box::new(phone.adapter.connect(port).await?), "xide-phone");
        service.rsd_checkin().await?;
        let mut inspector = Self(RemoteServerClient::new(service.get_socket().ok_or("no connection")?));
        // It greets with two messages, which must not be taken for answers.
        while inspector.answer().await?.as_ref().and_then(Value::as_string) != Some("hostApiVersion") {}
        Ok(inspector)
    }

    async fn ask(&mut self, method: &str, arguments: Vec<Value>) -> Result<(), Any> {
        Ok(self.0.call_method(0, Some(method), Some(arguments.into_iter().map(AuxValue::archived_value).collect()), true).await?)
    }

    async fn answer(&mut self) -> Result<Option<Value>, Any> {
        Ok(timeout(Duration::from_secs(5), self.0.read_message(0)).await.map_err(|_| "the accessibility service does not answer")??.data)
    }

    async fn ask_attribute(&mut self, element: &Id, name: &str) -> Result<(), Any> {
        let element = object("AXAuditElement_v1", "PlatformElementValue_v1", Value::Data(element.clone()));
        self.ask("deviceElement:valueForAttribute:", vec![element, object("AXAuditElementAttribute_v1", "AttributeNameValue_v1", name.into())]).await
    }

    async fn label(&mut self, element: &Id) -> Result<String, Any> {
        self.ask_attribute(element, "Label").await?;
        Ok(self.answer().await?.as_ref().and_then(|v| v.as_dictionary()?.get("Value")?.as_string()).unwrap_or_default().trim().to_string())
    }
}

fn plain(value: Value) -> Value { Dictionary::from_iter([("ObjectType", Value::from("passthrough")), ("Value", value)]).into() }
fn object(kind: &str, field: &str, value: Value) -> Value {
    Dictionary::from_iter([("ObjectType", Value::from(kind)), ("Value", plain(Dictionary::from_iter([(field, plain(value))]).into()))]).into()
}
/// The other way round. The value may be an object itself.
fn field<'a>(object: &'a Value, name: &str) -> Option<&'a Value> {
    let inside = |v: &'a Value, name: &str| v.as_dictionary()?.get(name);
    let found = inside(inside(inside(object, "Value")?, "Value")?, name)?;
    match inside(found, "ObjectType")?.as_string() { Some("passthrough") => inside(found, "Value"), _ => Some(found) }
}
fn text<'a>(object: &'a Value, name: &str) -> &'a str { field(object, name).and_then(Value::as_string).unwrap_or_default() }
fn id(element: &Value) -> Option<Id> { Some(field(element, "PlatformElementValue_v1")?.as_data().filter(|d| d.len() > 4)?.to_vec()) }
/// The app as an element, from any element in it.
fn app_of(element: &Id) -> Id { [&element[..4], &[0; 8], &[1], &[0; 7]].concat() }

async fn front(phone: &mut Phone) -> Result<Front, Any> {
    let mut inspector = Inspector::connect(phone).await?;
    let mut first = None;
    // The first one on the screen, or else the last: a game may have none, but XLauncher's button over it does.
    for which in [0, 1] {
        if first.is_some() { break; }
        inspector.ask("deviceFetchSpecialElement:", vec![which.into()]).await?;
        first = inspector.answer().await?;
    }
    let first = first.ok_or("nothing on the screen has a label")?;
    let start = id(&first).ok_or("the accessibility service gave no element")?;
    let name = inspector.label(&app_of(&start)).await?;
    let mut shown = text(&first, "AccessibilityIdentifier_v1").to_string();
    if shown.is_empty() { shown = inspector.label(&start).await?; }
    let pid = u32::from_le_bytes(start[..4].try_into()?);
    // (The app service knows it too, but can stop answering until the iPhone restarts.)
    let mut tools = RemoteServerClient::connect_rsd(&mut phone.adapter, &mut phone.services).await?;
    let mut processes = DeviceInfoClient::new(&mut tools).await?;
    let path = timeout(Duration::from_secs(5), processes.execname_for_pid(pid)).await.map_err(|_| "the iPhone does not say which app is in front")??;
    let name = if name.is_empty() { path.rsplit('/').next().unwrap_or_default().into() } else { name }; // the program's, when the app gives none
    Ok(Front { name, inside: path.contains("/LiveProcess.appex/"), system: path.ends_with("/SpringBoard"), first: shown, start, path })
}

/// What is in front, and the page if it is the Home Screen.
pub async fn here(phone: &mut Phone) -> Result<(Front, Option<Page>), Any> {
    let front = front(phone).await?;
    if !front.system { return Ok((front, None)); }
    let mut springboard = SpringBoardServicesClient::connect_rsd(&mut phone.adapter, &mut phone.services).await?;
    let page = page(&springboard.get_icon_state(Some("2")).await?, &front.first);
    Ok((front, page))
}

/// The state is the dock and then every page. The page that shows is the one that starts with the first icon on the screen.
fn page(state: &Value, first: &str) -> Option<Page> {
    let names = |page: &Value| Some(page.as_array()?.iter().map(|icon| icon.as_dictionary().and_then(|i| i.get("displayName")?.as_string()).unwrap_or_default().to_string()).collect::<Vec<_>>());
    let mut pages = state.as_array()?.iter().map(names).collect::<Option<Vec<_>>>()?;
    if pages.is_empty() || simple(first).is_empty() { return None; }
    let dock = pages.remove(0);
    let mut same = (0..pages.len()).filter(|i| pages[*i].first().is_some_and(|name| simple(name) == simple(first)));
    let (Some(index), None) = (same.next(), same.next()) else { return None };
    Some(Page { number: index + 1, of: pages.len(), icons: pages.swap_remove(index), dock })
}

/// Puts the page's icons at their place in the grid, instead of the labels that were read: a tap on a label does not open the app.
/// Only if at least half of the labels are where the grid has them: a folder, a menu or an alert in front, a widget or a gap means
/// that the places are not to be trusted.
/// shortcut: the grid was measured on an iPhone 15 Pro Max; on another size the labels are elsewhere, so nothing changes until it is measured too.
pub fn add_icons(page: &Page, lines: &mut Vec<Line>) {
    const STEP: f64 = 0.2293;
    let icons: Vec<(&String, Point)> = page.icons.iter().enumerate()
        .map(|(i, name)| (name, Point::new(0.156 + STEP * (i % 4) as f64, 0.1262 + 0.1146 * (i / 4) as f64))).collect();
    let is_label = |line: &Line, (name, icon): &(&String, Point)| {
        let label = screen::center(line);
        simple(&screen::text(line)) == simple(name) && (label.x - icon.x).abs() < 0.04 && (label.y - icon.y - 0.05).abs() < 0.015
    };
    let read = icons.iter().filter(|icon| lines.iter().any(|line| is_label(line, icon))).count();
    if icons.len() > 24 || read * 2 < icons.len() { return; }
    lines.retain(|line| !icons.iter().any(|icon| is_label(line, icon)));
    // The dock has no labels, and is centered.
    let left = 0.5 - STEP * (page.dock.len() as f64 - 1.0) / 2.0;
    let dock = page.dock.iter().enumerate().map(|(i, name)| (name, Point::new(left + STEP * i as f64, 0.9274)));
    lines.extend(icons.iter().copied().chain(dock).filter(|(name, _)| !name.is_empty())
        .map(|(name, at)| vec![Word { text: name.clone(), sure: 100.0, left: at.x, top: at.y, right: at.x, bottom: at.y }]));
}

/// One line that says where the iPhone is.
pub fn place(front: &Front, page: Option<&Page>) -> String {
    match page {
        Some(page) => format!("Home Screen, page {} of {}", page.number, page.of),
        None if front.system => format!("A system screen (App Library, app switcher, lock screen, folder, alert ...) that starts with \"{}\"", front.first),
        None => format!("{}{}", front.name, if front.inside { ", inside XLauncher" } else { "" }),
    }
}

struct Node { text: String, children: Vec<Id> }

/// Everything the app in front has: one line each with its kind, state and identifier, indented by depth.
/// Also what is scrolled away or covered, so it does not prove that something can be tapped.
pub async fn tree(phone: &mut Phone) -> Result<String, Any> {
    let front = front(phone).await?;
    let mut inspector = Inspector::connect(phone).await?;
    let start = Instant::now();
    let (mut nodes, mut asked, mut order) = (HashMap::new(), HashSet::new(), Vec::new());
    let mut next = vec![front.start.clone(), app_of(&front.start)];
    // An answer holds the way down to the element and what is around it, never everything below, so ask again at each end,
    // also when another answer had something below it: that may be only a part.
    while !next.is_empty() && start.elapsed().as_secs() < 20 {
        let round: Vec<Id> = take(&mut next).into_iter().filter(|id| asked.insert(id.clone())).collect();
        for id in &round { inspector.ask_attribute(id, "_AXHierarchyElementsAttribute").await?; }
        for _ in &round {
            if let Some(answer) = inspector.answer().await? { collect(&answer, &mut nodes, &mut order, &mut next); }
        }
        next.retain(|id| !asked.contains(id));
    }
    let mut said = String::new();
    let inner: HashSet<Id> = nodes.values().flat_map(|n| n.children.iter().cloned()).collect();
    let mut left: Vec<(Id, usize)> = order.into_iter().filter(|id| !inner.contains(id)).map(|id| (id, 0)).rev().collect();
    while let Some((id, depth)) = left.pop() {
        let Some(node) = nodes.remove(&id) else { continue }; // each once
        if !node.text.is_empty() { said += &format!("{}{}\n", "  ".repeat(depth), node.text); }
        left.extend(node.children.into_iter().rev().map(|c| (c, depth + usize::from(!node.text.is_empty()))));
    }
    if !next.is_empty() { said += "(cut off after 20 seconds)\n"; }
    Ok(said)
}

fn collect(node: &Value, nodes: &mut HashMap<Id, Node>, order: &mut Vec<Id>, ends: &mut Vec<Id>) -> Option<Id> {
    let element = field(node, "AuditElementValue_v1")?;
    let id = id(element)?;
    let children: Vec<Id> = field(node, "ChildrenValue_v1").and_then(Value::as_array).into_iter().flatten().filter_map(|c| collect(c, nodes, order, ends)).collect();
    if children.is_empty() { ends.push(id.clone()); }
    if !nodes.contains_key(&id) {
        let (label, name) = (text(node, "HumanReadableDescriptionValue_v1").trim(), text(element, "AccessibilityIdentifier_v1"));
        // Without a label there is only the class, as <UIView>.
        let text = if label.is_empty() || label.starts_with('<') { String::new() } else if name.is_empty() { label.into() } else { format!("{label}  [{name}]") };
        nodes.insert(id.clone(), Node { text: text.replace('\n', " "), children });
        order.push(id.clone());
    } else {
        let known = &mut nodes.get_mut(&id)?.children;
        for child in children { if !known.contains(&child) { known.push(child); } }
    }
    Some(id)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn icons(names: &[&str]) -> Value { Value::Array(names.iter().map(|n| Dictionary::from_iter([("displayName", Value::from(*n))]).into()).collect()) }

    #[test]
    fn finds_the_page() {
        let state = Value::Array(vec![icons(&["Phone"]), icons(&["Files", "Notes"]), icons(&["\u{200e}Maps", "Clock"]), icons(&["Twice"]), icons(&["Twice"])]);
        let found = page(&state, "Maps").unwrap();
        assert_eq!((found.number, found.of, found.icons[1].as_str(), found.dock[0].as_str()), (2, 4, "Clock", "Phone"));
        // Not the first icon of a page, or of two pages.
        for first in ["Clock", "", "Twice"] { assert_eq!(page(&state, first), None, "{first}"); }
    }

    #[test]
    fn puts_icons_in_the_grid() {
        let name = |names: &[&str]| names.iter().map(|n| n.to_string()).collect::<Vec<_>>();
        let page = Page { number: 1, of: 1, icons: name(&["Files", "Notes", "Maps", "Clock", "Void"]), dock: name(&["Phone", "Mail", "Web"]) };
        let label = |text: &str, x: f64, y: f64| vec![Word { text: text.into(), sure: 90.0, left: x - 0.03, top: y - 0.005, right: x + 0.03, bottom: y + 0.005 }];
        let read = vec![label("13:20", 0.15, 0.03), label("Files", 0.156, 0.176), label("Notes", 0.385, 0.176), label("Maps", 0.615, 0.176)];
        let mut lines = read.clone();
        add_icons(&page, &mut lines);
        assert_eq!(lines.iter().map(|l| screen::text(l)).collect::<Vec<_>>(), ["13:20", "Files", "Notes", "Maps", "Clock", "Void", "Phone", "Mail", "Web"]);
        let near = |i: usize, x: f64, y: f64| { let at = screen::center(&lines[i]); assert!((at.x - x).abs() < 1e-9 && (at.y - y).abs() < 1e-9, "{i} {at:?}") };
        near(1, 0.156, 0.1262);
        near(5, 0.156, 0.2408);
        near(6, 0.2707, 0.9274);
        // Something covers most of the page, or the icons are elsewhere: only what was read.
        for lines in [read[..3].to_vec(), read.iter().map(|l| label(&l[0].text, l[0].left + 0.03, l[0].top + 0.1)).collect()] {
            let mut after = lines.clone();
            add_icons(&page, &mut after);
            assert_eq!(after, lines);
        }
    }

    #[test]
    fn collects_the_tree() {
        let node = |n: u8, label: &str, children: Vec<Value>| {
            let id = [vec![n; 4], vec![0; 16]].concat();
            let fields = [("AuditElementValue_v1", object("AXAuditElement_v1", "PlatformElementValue_v1", Value::Data(id))),
                ("HumanReadableDescriptionValue_v1", plain(label.into())), ("ChildrenValue_v1", plain(Value::Array(children)))];
            Value::from(Dictionary::from_iter([("ObjectType", Value::from("AXAuditNode_v1")), ("Value", plain(Dictionary::from_iter(fields).into()))]))
        };
        let (mut nodes, mut order, mut ends) = (HashMap::new(), Vec::new(), Vec::new());
        collect(&node(1, "Settings ", vec![node(2, "<UIView>", vec![])]), &mut nodes, &mut order, &mut ends);
        // Asked again further down: the children add up.
        collect(&node(1, "Settings ", vec![node(2, "<UIView>", vec![node(3, "Apps Button", vec![])])]), &mut nodes, &mut order, &mut ends);
        let seen = |n: u8| &nodes[&[vec![n; 4], vec![0; 16]].concat()];
        assert_eq!((seen(1).text.as_str(), seen(2).text.as_str(), seen(3).text.as_str(), order.len()), ("Settings", "", "Apps Button", 3));
        assert_eq!(seen(2).children.len(), 1);
        assert_eq!(ends.iter().map(|id| id[0]).collect::<Vec<_>>(), [2, 3]);
    }
}
