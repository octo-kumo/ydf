import std.test;
import std.fs;
import storage from "./src/storage.y";
import smart from "./src/smart.y";
import std.json;
import usage from "./src/usage.y";
import display from "./src/display.y";

let t = storage.topology();
for name in ["nvme0n1", "nvme1n1", "nvme2n1", "nvme3n1"] {
    t.disks += { name: name, model: "SSD", size: 2199023255552, health: none };
    for p in ["p1", "p2", "p4"] {
        let node = name + p;
        t.sources["/dev/" + node] = node;
        t.parents[node] = [name];
    };
};
t.devices["259:3"] = "nvme2n1p1";
let root = ["nvme2n1p2", "nvme2n1p4"];
for member in root { t.pools[member] = root; };
let info =
    "46 1 0:37 /@ / rw shared:1 - btrfs /dev/nvme2n1p4 rw\n" +
    "59 46 0:38 /@home /home rw - btrfs /dev/nvme2n1p2 rw\n" +
    "65 46 259:3 / /boot/efi rw - vfat /dev/disk/by-uuid/abc rw\n" +
    "71 46 0:53 / /mnt/mass rw - btrfs /dev/nvme0n1p1 rw\n" +
    "75 59 0:53 /steam /games/Steam\\040Library rw - btrfs /dev/nvme0n1p1 rw\n" +
    "79 59 0:53 /pics /home/pics rw - btrfs /dev/nvme0n1p1 rw\n" +
    "81 59 0:81 / /cloud rw - fuse.portal /dev/nvme0n1p1 rw\n" +
    "82 59 0:82 / /run rw - tmpfs tmpfs rw\n" +
    "83 59 7:0 / /image rw - ext4 /dev/loop0 rw\n" +
    "84 59 0:84 / /fake rw - btrfs /dev/../nvme0n1p1 rw\n" +
    "invalid\n";
let vs = storage.volumes(t, info);
test.group("Physical disks, partitions and aliases");
test.ck_eq("three filesystems", len(vs), 3);
test.ck_eq("two Btrfs members", len(vs[0].members), 2);
test.ck_eq("same underlying disk", len(vs[0].disks), 1);
test.ck_eq("different anonymous IDs collapsed", len(vs[0].mounts), 2);
test.ck_str("device ID resolves mount source alias", vs[1].kind, "vfat");
test.ck_str("mountinfo escaping", vs[2].mounts[2].path, "/games/Steam Library");
let style: display.Style = { width: 80, color: false, ascii: true, mounts: false };
vs[0].reading.usage = usage.space(4096, 100, 75, 70);
let output = display.render(style, t.disks, vs);
test.ck("mount count", output.contains("/mnt/mass +2"), "");
test.ck("unused E2 still present", output.contains("nvme3n1") && output.contains("No mounted filesystems"), "");
test.ck("unavailable usage stays unknown", output.contains("usage unavailable"), "");
test.ck("only one root reading", output.split("25.0%").length == 2, "");
test.ck_eq("reserved blocks excluded from used", vs[0].reading.usage!.used, 102400);
test.ck_eq("available to ordinary users", vs[0].reading.usage!.avail, 286720);
test.ck("invalid counters", usage.space(4096, 5, 6, 0) == none, "");
test.ck("overflow", usage.space(4096, 9223372036854775807, 0, 0) == none, "");
test.ck_str("binary units", display.size(1099511627776), "1.00 TiB");

test.group("E2 subvolumes and cross-disk pools");
let future = "11 1 0:42 /@ /media/E2 rw - btrfs /dev/nvme3n1p1 rw\n" +
             "12 1 0:43 /@data /home/data rw - btrfs /dev/nvme3n1p1 rw\n";
let e2 = storage.volumes(t, future);
test.ck_eq("one E2 filesystem", len(e2), 1);
test.ck_eq("two E2 mounts", len(e2[0].mounts), 2);
let pool = ["nvme1n1p1", "nvme3n1p1"];
for member in pool { t.pools[member] = pool; };
let shared = storage.volumes(t, future + "13 1 0:44 /@cache /cache rw - btrfs /dev/nvme1n1p1 rw\n");
test.ck_eq("one pool", len(shared), 1);
test.ck_eq("both owners", len(shared[0].disks), 2);
shared[0].reading.usage = usage.space(1024, 50, 0, 0);
style.mounts = true;
let detail = display.render(style, t.disks, shared);
test.ck_eq("one usage reading for two disks", len(detail.split("100.0%")), 2);
test.ck("all aliases", detail.contains("/media/E2") && detail.contains("/home/data") && detail.contains("/cache"), "");
t.parents["dm-0"] = ["md0"];
t.parents["md0"] = ["nvme0n1p1", "nvme1n1p1"];
t.devices["253:0"] = "dm-0";
let mapped = storage.volumes(t, "1 0 253:0 / /crypt rw - ext4 /dev/mapper/crypt rw\n");
test.ck_eq("MD and device mapper", len(mapped[0].disks), 2);

test.group("rclone quotas");
let cloud =
    "980 59 0:85 / /mnt/GDrive rw - fuse.rclone private-alias: rw\n" +
    "981 59 0:85 /photos /photos rw - fuse.rclone private-alias: rw\n";
let cloud_only = storage.volumes(t, cloud);
test.ck_eq("one rclone filesystem", len(cloud_only), 1);
test.ck_eq("no physical owner", len(cloud_only[0].disks), 0);
test.ck_eq("local mode excludes cloud", len(storage.volumes(t, cloud, true)), 0);
test.ck_eq("local and cloud coexist", len(storage.volumes(t, info + cloud)), 4);
test.ck("zeroed FUSE counters unknown", usage.space(0, 0, 0, 0) == none, "");
cloud_only[0].reading.usage = usage.space(1024, 5368709120, 5367656448, 5367656448);
let full = display.render(style, t.disks, cloud_only);
test.ck("cloud total and path", full.contains("Cloud") && full.contains("5.00 TiB") &&
    full.contains("/mnt/GDrive"), "");
test.ck("small nonzero usage remains visible", full.contains("<0.1%"), "");
test.ck("hide remote in expanded view", !full.contains("private-alias"), "");
style.mounts = false;
let compact = display.render(style, t.disks, cloud_only);
test.ck("hide remote in default view", !compact.contains("private-alias") && compact.contains("rclone"), "");
let private = storage.volumes(t, "1 0 0:90 / /mnt rw - fuse.rclone :drive,token=secret:path rw");
test.ck_eq("no source saved as a device", len(private[0].members), 0);
test.ck("redact inline options", !display.render(style, [], private).contains("secret"), "");

test.group("SSD endurance");
def counters(text: str) -> storage.Health {
    if let { value: doc } = json.parse(text) { return smart.attributes(doc); };
    test.ck("valid SMART fixture", false, text);
    { life: none, written_tb: none }
};
t.disks[0].health = some(counters("{\"nvme_smart_health_information_log\":{\"percentage_used\":7,\"data_units_written\":25000000}}"));
t.disks[1].health = some(counters("{\"nvme_smart_health_information_log\":{\"percentage_used\":110}}"));
t.disks[2].health = some(counters("{\"ata_smart_attributes\":{\"table\":[{\"name\":\"SSD_Life_Left\",\"value\":80},{\"name\":\"Total_LBAs_Written\",\"raw\":{\"value\":1953125000}}]}}"));
let health = display.render(style, t.disks, vs);
test.ck("NVMe decimal TB", health.contains("93% life left  12.80 TB written"), "");
test.ck("exceeded endurance, missing writes", health.contains("0% life left  ? TB written"), "");
test.ck("ATA normalized life and LBA count", health.contains("80% life left  1.00 TB written"), "");

test.group("Terminal safety and layout");
test.ck_str("controls, bidi and invalid UTF-8", display.clean("a\\b\x1b[2J\n\xc2\x9b\xe2\x80\xae\xff"), "a\\b?[2J????");
test.ck_str("non-ASCII paths", display.clean("/写真/été"), "/写真/été");
style.mounts = false;
for width in [32, 44, 68, 78, 80, 90, 100, 120] {
    style.width = width;
    let fits = true;
    for line in display.render(style, t.disks, vs).lines() {
        if (len(line) > width || line.contains("\x1b")) { fits = false; };
    };
    test.ck("plain " + width as str + " columns", fits, "");
};

test.group("Read-only mount verification");
let live = "";
if let { value: text } = fs.read_text("/proc/self/mountinfo", 8388608) { live = text; }
else { eprintln("cannot read mountinfo"); exit(1); };
let id = 0;
for line in live.lines() {
    let fields = line.split(" ");
    if (len(fields) > 4 && fields[4] == "/") { id = (fields[0] to long)!; };
};
let v = vs[0];
v.mounts = [{ id: -1, path: "/" }];
v.reading.usage = none;
v.reading = usage.probe(v.mounts);
test.ck("reject a stale mount ID", v.reading.usage == none, "");
v.mounts += { id: id, path: "/" };
v.reading = usage.probe(v.mounts);
test.ck("retry another path", v.reading.usage != none, "");
cloud_only[0].mounts = v.mounts;
usage.collect(cloud_only);
test.ck("worker returns verified reading", cloud_only[0].reading.usage != none, "");
test.ck_str("mount mismatch detail", usage.probe([{ id: -1, path: "/" }]).reason, "mount ID mismatch");
test.ck_str("missing path", usage.probe([{ id: 0, path: "/proc/ydf-missing" }]).reason, "open_path: path missing");
test.ck_str("wide column", display.padded("写真", 6), "写真  ");
test.ck_str("combining column", display.padded("é", 2), "é ");
test.ck_str("wide suffix", display.clip("abcdefgh写真", 5), "...真");

test.group("remote deadline");
let pair = [cloud_only[0], {...cloud_only[0], mounts: [{ id: -2, path: "/" }]}];
let release = sem(0);
let finished = sem(0);
def fake(mounts: [storage.Mount]) -> storage.Reading {
    if (mounts[0].id == -2) { wait release; post finished; };
    { usage: none, reason: "complete" }
};
let start = clock_us();
usage.collect_remote(pair, fake, 100);
let spent = clock_us() - start;
post release;
test.ck("worker remains live", wait_for(finished, 1000), "");
test.ck("bounded aggregate wait", spent >= 70000 && spent < 800000, spent as str);
test.ck_str("retain completed result", pair[0].reading.reason, "complete");
test.ck_str("discard late result", pair[1].reading.reason, "quota timed out");
exit(test.report());
