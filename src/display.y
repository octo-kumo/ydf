import std.tui;
import std.utf8;
import storage;

type Style = { width: long, color: bool, ascii: bool, mounts: bool };

def paint(s: Style, code: str, text: str) -> str {
    if (s.color) { "\x1b[" + code + "m" + text + "\x1b[0m" } else { text }
};

// Mount paths and model strings are data. Reject terminal controls, invalid
// UTF-8 and directional overrides before introducing our own formatting.
def clean(text: str) -> str {
    let out = utf8.builder();
    for cp in utf8.codes(text) {
        if (cp < 32 || (cp >= 127 && cp <= 159) || cp == 0x61c ||
            (cp >= 0x200b && cp <= 0x200f && cp != 0x200d) || (cp >= 0x2028 && cp <= 0x202e) ||
            (cp >= 0x2060 && cp <= 0x206f) || cp == 0xfeff || cp == 0xfffd) {
            utf8.push_byte(out, 63);
        } else { utf8.push_cp(out, cp); };
    };
    utf8.build(out)
};

// Keep the end of long mount points. Measure whole grapheme clusters.
def clip(text: str, limit: long) -> str {
    if (limit <= 0) { return ""; };
    if (tui.cell_width(text) <= limit) { return text; };
    if (limit <= 3) { return ".".repeat(limit); };
    "..." + tui.clip_left(text, limit - 3)
};

def padded(text: str, cells: long) -> str {
    text + " ".repeat(max(0, cells - tui.cell_width(text)))
};

def size(n: long) -> str {
    let units = ["B", "KiB", "MiB", "GiB", "TiB", "PiB", "EiB"];
    let value = n as float;
    let i = 0;
    while (value >= 1024.0 && i < 6) { value /= 1024.0; i++; };
    let number = if (i == 0 || value >= 100.0) { f"{value:.0f}" }
        else if (value >= 10.0) { f"{value:.1f}" }
        else { f"{value:.2f}" };
    number + " " + units[i]
};

def meter(s: Style, ratio: float, width: long) -> str {
    let color = if (ratio >= 0.90) { "91" } else if (ratio >= 0.75) { "93" } else { "36" };
    let percent = ratio * 100.0;
    let label = f"{percent:.1f}%".pad_left(6);
    if (percent > 0.0 && percent < 0.1) { label = " <0.1%"; };
    if (percent > 99.9 && percent < 100.0) { label = ">99.9%"; };
    if (width <= 0) { return paint(s, color, label); };
    let steps = if (s.ascii) { 1 } else { 8 };
    let ticks = (ratio * ((width * steps) as float) + 0.5) as long;
    let full = ticks / steps;
    let solid = if (s.ascii) { "#".repeat(full) } else { "█".repeat(full) };
    if (ticks % steps != 0) {
        solid += utf8.chr(0x2590 - ticks % steps);
        full++;
    };
    let empty = if (s.ascii) { "." } else { "░" };
    paint(s, color, solid) + paint(s, "2", empty.repeat(width - full)) +
        " " + paint(s, color, label)
};

def summary(v: storage.Volume, limit: long) -> str {
    let label = clean(v.mounts[0].path);
    // Two short paths are often more useful than a count (e.g. / and /home).
    if (len(v.mounts) == 2) {
        let both = label + "  " + clean(v.mounts[1].path);
        if (tui.cell_width(both) <= limit) { return both; };
    };
    let extra = if (len(v.mounts) > 1) { " +" + (len(v.mounts) - 1) as str } else { "" };
    clip(label, limit - tui.cell_width(extra)) + extra
};

def row(s: Style, v: storage.Volume) -> str {
    let compact = s.width < 68;
    let bar = if (s.width >= 90) { 18 } else if (s.width >= 78) { 10 } else { 0 };
    // Two-space indent, type, percentage, two labelled byte counts and gutters.
    let room = if (compact) { s.width - 10 } else { s.width - 50 - bar };
    if (room > 28) { room = 28; };
    let label = summary(v, room);
    if (s.mounts) {
        if (v.kind == "fuse.rclone") {
            label = if (len(v.mounts) == 1) { "1 mount" } else { len(v.mounts) as str + " mounts" };
        } else { label = clean(join(v.members, "+")); };
    };
    let kind = if (v.kind == "fuse.rclone") { "rclone" } else { clip(clean(v.kind), 6) };
    let field = if (!compact && tui.cell_width(label) > room) { label + "\n  " + " ".repeat(room) }
        else { padded(label, room) };
    let name = if (compact) { "  " + label + "  " + paint(s, "2", kind) }
        else { "  " + field + "  " + paint(s, "2", padded(kind, 6)) };
    let gap = if (compact) { "\n    " } else { "  " };
    let line = name + gap;
    if let some(u) = v.reading.usage {
        let ratio = (u.used as float) / (u.total as float);
        let used = size(u.used);
        let avail = size(u.avail);
        if (compact) {
            line += meter(s, ratio, 0) + "  " + used + " used";
            line += (if (s.width < 44) { "\n            " } else { "  " }) + avail + " avail";
        } else {
            line += meter(s, ratio, bar) + "  " + used.pad_left(8) + paint(s, "2", " used")
                + "  " + avail.pad_left(8) + paint(s, "2", " avail");
        };
    } else {
        line += paint(s, "33", v.reading.reason);
    };
    if (s.mounts) {
        let paths: [str] = [];
        for i in 0..len(v.mounts) {
            let branch = if (s.ascii) { "- " }
                else if (i + 1 == len(v.mounts)) { "└─ " } else { "├─ " };
            paths += paint(s, "2", branch) + clean(v.mounts[i].path);
        };
        line += "\n    " + join(paths, "\n    ");
    };
    line
};

def render(s: Style, disks: [storage.Disk], volumes: [storage.Volume]) -> str {
    if (len(disks) == 0 && len(volumes) == 0) { return "No physical disks found."; };
    let lines: [str] = [];
    for d in disks {
        let name = clean(d.name);
        let capacity = size(d.size);
        let header = paint(s, "1;36", name) + "  " + paint(s, "1", capacity.pad_left(8));
        let room = s.width - tui.cell_width(name) - 12;
        let health = "";
        if let some(h) = d.health {
            let life = if let some(p) = h.life { p as str + "%" } else { "?" };
            let writes = if let some(tb) = h.written_tb { f"{tb:.2f}" } else { "?" };
            health = life + " life left  " + writes + " TB written";
            if (len(health) + 2 > room) {
                health = "\n  " + life + " life left" +
                    (if (len(health) + 2 > s.width) { "\n  " } else { "  " }) + writes + " TB written";
            } else {
                room -= len(health) + 2;
                health = "  " + health;
            };
        };
        if (room > 3 && d.model != "") {
            let model = clean(d.model);
            if (tui.cell_width(model) > room) {
                model = tui.clip_right(model, room - 3) + "...";
            };
            header += "  " + paint(s, "2", model);
        };
        if (len(lines) > 0) { lines += ""; };
        lines += header + health;
        let mounted = false;
        let shared = false;
        for v in volumes {
            if (len(v.disks) == 1 && v.disks[0] == d.name) {
                lines += row(s, v);
                mounted = true;
            } else if (len(v.disks) > 1) {
                for owner in v.disks {
                    if (owner == d.name) { shared = true; };
                };
            };
        };
        if (shared) { lines += paint(s, "2", "  Shared filesystem below"); }
        else if (!mounted) { lines += paint(s, "2", "  No mounted filesystems"); };
    };
    // A spanning filesystem has one reading for the pool, never one per disk.
    for v in volumes {
        if (len(v.disks) > 1) {
            lines += "";
            lines += paint(s, "1", "Shared  " + clean(join(v.disks, " + ")));
            lines += row(s, v);
        };
    };
    for v in volumes {
        if (v.kind != "fuse.rclone") { continue; };
        if (len(lines) > 0) { lines += ""; };
        let header = paint(s, "1;35", "Cloud");
        if let some(u) = v.reading.usage { header += "    " + paint(s, "1", size(u.total).pad_left(8)); };
        lines += header;
        lines += row(s, v);
    };
    join(lines, "\n")
};

export { Style, clip, padded, render, clean, size };
