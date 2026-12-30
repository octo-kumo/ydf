import std.fs;
import std.json;
import std.process;
import storage;

def query(program: str, args: [str]) -> json.Val? {
    match process.command(program, args).capture([], 131072) {
        { error: _ } => none,
        { value: out } => {
            // smartctl can return valid counters alongside health warning bits.
            match json.parse(from_bytes(out.stdout)) {
                { value: doc } => some(doc),
                { error: _ } => none
            }
        }
    }
};

def nvme(used: long, written: long, unit: long) -> storage.Health {
    let h: storage.Health = { life: none, written_tb: none };
    if (used >= 0 && used <= 255) { h.life = some(max(0, 100 - used)); };
    if (written >= 0) { h.written_tb = some((written as float) * (unit as float) / 1e12); };
    h
};

def cached(name: str) -> storage.Health? {
    let service = "org.freedesktop.UDisks2";
    let opts = ["--system", "--json=short", "--timeout=1s", "--allow-interactive-authorization=no"];
    let block = query("/usr/bin/busctl", opts + ["get-property", service,
        "/org/freedesktop/UDisks2/block_devices/" + name, service + ".Block", "Drive"]);
    if (block == none) { return none; };
    let drive = block!.get_str("data", "");
    if (!drive.starts_with("/org/freedesktop/UDisks2/drives/")) { return none; };
    let reply = query("/usr/bin/busctl", opts + ["call", service, drive,
        service + ".NVMe.Controller", "SmartGetAttributes", "a{sv}", "0"]);
    if (reply == none) { return none; };
    let data = reply!.get_arr("data");
    if (data == none || len(data!) == 0) { return none; };
    let used = data![0].field("percent_used");
    let written = data![0].field("total_data_written");
    if (used == none && written == none) { return none; };
    // UDisks already converts NVMe data units to bytes.
    some(nvme(if (used == none) { -1 } else { used!.get_long("data", -1) },
        if (written == none) { -1 } else { written!.get_long("data", -1) }, 1))
};

def attributes(doc: json.Val) -> storage.Health {
    if let some(log) = doc.field("nvme_smart_health_information_log") {
        return nvme(log.get_long("percentage_used", -1), log.get_long("data_units_written", -1), 512000);
    };
    let h: storage.Health = { life: none, written_tb: none };
    let ata = doc.field("ata_smart_attributes");
    if (ata == none) { return h; };
    let table = ata!.get_arr("table");
    if (table == none) { return h; };
    // ATA attribute IDs and raw units vary by vendor. Use named counters only.
    for row in table! {
        let name = row.get_str("name", "");
        if (name == "SSD_Life_Left" || name == "Percent_Lifetime_Remain" || name == "Media_Wearout_Indicator") {
            let life = row.get_long("value", -1);
            if (life >= 0 && life <= 100) { h.life = some(life); };
        } else if (name == "Total_LBAs_Written" || name == "Host_Writes_32MiB") {
            let raw = row.field("raw");
            if (raw == none) { continue; };
            let count = raw!.get_long("value", -1);
            let unit = if (name == "Host_Writes_32MiB") { 33554432 } else { doc.get_long("logical_block_size", 512) };
            if (count >= 0 && unit > 0) { h.written_tb = some((count as float) * (unit as float) / 1e12); };
        };
    };
    h
};

def read(name: str) -> storage.Health {
    if (name.starts_with("nvme")) {
        if let some(h) = cached(name) { return h; };
    };
    for path in ["/usr/sbin/smartctl", "/usr/bin/smartctl"] {
        if (!fs.exists(path)) { continue; };
        if let some(doc) = query(path, ["-j", "-i", "-A", "/dev/" + name]) { return attributes(doc); };
        break;
    };
    { life: none, written_tb: none }
};

export { read, attributes };
