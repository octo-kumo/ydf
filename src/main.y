import std.env;
import std.fs;
import std.tui;
import display;
import storage;
import smart;
import usage;

def help() {
    println("ydf  Show physical disks and mounted rclone drives.\n\n" +
          "Usage: ydf [-m] [--local] [--no-color] [--ascii]\n\n" +
          "  -m, --mounts    List every mount path and backing device\n" +
          "  -l, --local     Show only physical disks and skip rclone queries\n" +
          "      --no-color  Disable terminal colors\n" +
          "      --ascii     Use plain ASCII bars\n" +
          "  -h, --help      Show this help\n\n" +
          "Disk headings show capacity, SSD life left and TB written when available.\n" +
          "Filesystem usage is counted once across subvolumes and bind mounts.\n" +
          "+N means N more paths.");
};

def main(args: [str]) -> long {
    let tty = tui.is_tty(1);
    let dumb = env.get("TERM") == some("dumb");
    let style: display.Style = {
        width: if (tty) { tui.size().cols } else { 100 },
        color: tty && !dumb && env.get("NO_COLOR") == none,
        ascii: !tty || dumb, mounts: false
    };
    let local_only = false;
    for arg in args[1:] {
        if (arg == "--help" || arg == "-h") { help(); return 0; }
        else if (arg == "--mounts" || arg == "-m") { style.mounts = true; }
        else if (arg == "--local" || arg == "-l") { local_only = true; }
        else if (arg == "--no-color") { style.color = false; }
        else if (arg == "--ascii") { style.ascii = true; }
        else { eprintln("ydf: unknown option. Try 'ydf --help'."); return 2; };
    };
    let t = storage.discover();
    if (t == none) { eprintln("ydf: cannot list /sys/block"); return 1; };
    let table = "";
    if let { value: text } = fs.read_text("/proc/self/mountinfo", 8388608) { table = text; }
    else { eprintln("ydf: cannot read mountinfo within 8 MiB"); return 1; };
    let volumes = storage.volumes(t!, table, local_only);
    for disk in t!.disks {
        if (disk.health != none) { disk.health = some(smart.read(disk.name)); };
    };
    usage.collect(volumes);
    let output = display.render(style, t!.disks, volumes) + "\n";
    if let { error: _ } = fs.from_fd(1).write_all(bytes(output)) {
        eprintln("ydf: output failed");
        return 1;
    };
    0
};

exit(main(argv()));
