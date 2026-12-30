// Kernel block names are the keys throughout. Only names obtained by
// enumerating sysfs ever become part of a sysfs path.
import std.fs;
import std.sort;

type Health = { life: long?, written_tb: float? };
type Disk = { name: str, model: str, size: long, health: Health? };
type Mount = { id: long, path: str };
type Usage = { total: long, used: long, avail: long };
type Reading = { usage: Usage?, reason: str };
type Volume = {
    kind: str, members: [str], disks: [str], mounts: [Mount],
    reading: Reading
};
type Topology = {
    disks: [Disk], devices: {str => str}, sources: {str => str},
    parents: {str => [str]}, pools: {str => [str]}
};

def topology() -> Topology {
    { disks: [], devices: {}, sources: {}, parents: {}, pools: {} }
};

def attr(path: str) -> str {
    if let { value: text } = fs.read_text(path, 4096) { return text.trim(); };
    ""
};

def children(path: str) -> [str] {
    if let { value: items } = fs.list_dir(path) { return items; };
    []
};

def physical(name: str, path: str) -> bool {
    // Exclude software devices, optical drives and eMMC auxiliary regions.
    if (!fs.is_dir(path + "/device") || fs.is_dir("/sys/devices/virtual/block/" + name)) {
        return false;
    };
    if (name.starts_with("vd") || name.starts_with("xvd") || name.starts_with("rbd")) {
        return false;
    };
    if (name.starts_with("mmcblk") && (name.contains("boot") || name.ends_with("rpmb"))) {
        return false;
    };
    if (name.starts_with("nvme")) {
        let transport = attr(path + "/device/transport");
        return transport == "" || transport == "pcie";
    };
    !name.starts_with("sr") && attr(path + "/device/type") != "5"
};

def register(t: Topology, name: str, path: str, parents: [str]) {
    let dev = attr(path + "/dev");
    if (dev != "") { t.devices[dev] = name; };
    t.sources["/dev/" + name] = name;
    t.parents[name] = parents;
};

def discover() -> Topology? {
    let t = topology();
    let names: [str] = [];
    if let { value: items } = fs.list_dir("/sys/block") { names = items; }
    else { return none; };
    for name in names {
        let path = "/sys/block/" + name;
        let parents = children(path + "/slaves");
        if (len(parents) == 0) {
            if (!physical(name, path)) { continue; };
            let sectors = attr(path + "/size") to long;
            if (sectors == none || sectors! <= 0 || sectors! > 9223372036854775807 / 512) {
                continue;
            };
            let model = attr(path + "/device/model");
            if (model == "") { model = attr(path + "/device/name"); };
            let disk: Disk = { name: name, model: model, size: sectors! * 512, health: none };
            if (name.starts_with("nvme") || (name.starts_with("sd") && attr(path + "/queue/rotational") == "0")) {
                disk.health = some({ life: none, written_tb: none });
            };
            t.disks += disk;
        } else if (name.starts_with("dm-")) {
            let alias = attr(path + "/dm/name");
            if (alias != "") { t.sources["/dev/mapper/" + alias] = name; };
        };
        register(t, name, path, parents);
        for child in children(path) {
            if (!child.starts_with(name)) { continue; };
            let node = path + "/" + child;
            if (fs.exists(node + "/partition")) { register(t, child, node, [name]); };
        };
    };
    for uuid in children("/sys/fs/btrfs") {
        let members = children("/sys/fs/btrfs/" + uuid + "/devices");
        for name in members { t.pools[name] = members; };
    };
    some(t)
};

// Partitions point at their whole disk, LVM/MD devices at their slaves.
// Visit each node only once even for a diamond or a changing topology.
def owners(t: Topology, members: [str]) -> [str] {
    let pending = members[:];
    let seen: {str => bool} = {};
    let i = 0;
    while (i < len(pending)) {
        let name = pending[i];
        i++;
        if (seen[name] != none) { continue; };
        seen[name] = true;
        if let some(parents) = t.parents[name] { pending += parents; };
    };
    let disks: [str] = [];
    for disk in t.disks {
        if (seen[disk.name] != none) { disks += disk.name; };
    };
    disks
};

// Decode backslashes last so a literal "\040" stays a literal "\040".
def unescape(s: str) -> str {
    s.replace("\\040", " ").replace("\\011", "\t").replace("\\012", "\n")
        .replace("\\043", "#").replace("\\134", "\\")
};

def shorter(a: Mount, b: Mount) -> bool {
    if (len(a.path) == len(b.path)) { a.path < b.path }
    else { len(a.path) < len(b.path) }
};

def volumes(t: Topology, info: str, local_only: bool = false) -> [Volume] {
    let result: [Volume] = [];
    let groups: {str => Volume} = {};
    for line in info.lines() {
        let sep = line.index_of(" - ");
        if (sep < 0) { continue; };
        let fields = line[:sep].split(" ");
        let fsinfo = line[sep + 3:].split(" ");
        if (len(fields) < 6 || len(fsinfo) < 3 || !fields[4].starts_with("/")) { continue; };
        let id = fields[0] to long;
        if (id == none || id! <= 0) { continue; };
        let kind = fsinfo[0];
        let key = "";
        let members: [str] = [];
        if (kind == "fuse.rclone") {
            if (local_only) { continue; };
            // Group aliases by the FUSE device ID. Never retain the private
            // rclone source, which can include a remote name or credentials.
            key = "rclone:" + fields[2];
        } else {
            // Btrfs subvolumes may have anonymous major:minor numbers.
            // Other filesystem types must match a real block device ID.
            let dev = t.devices[fields[2]];
            if (kind == "btrfs" && dev == none) { dev = t.sources[unescape(fsinfo[1])]; };
            if (dev == none) { continue; };
            members = [dev!];
            if (kind == "btrfs") {
                if let some(pool) = t.pools[dev!] { members = pool; };
            };
            key = members[0];
        };
        if (groups[key] == none) {
            let disks: [str] = [];
            if (kind != "fuse.rclone") {
                disks = owners(t, members);
                if (len(disks) == 0) { continue; };
            };
            let v: Volume = { kind: kind, members: members, disks: disks, mounts: [],
                              reading: { usage: none, reason: "usage unavailable" } };
            groups[key] = v;
            result += v;
        };
        let volume = groups[key]!;
        volume.mounts += { id: id!, path: unescape(fields[4]) };
    };
    for v in result { v.mounts = sort.by<Mount>(v.mounts, shorter); };
    sort.by<Volume>(result, def(a: Volume, b: Volume) -> bool {
        shorter(a.mounts[0], b.mounts[0])
    })
};

export { Disk, Health, Mount, Usage, Reading, Volume, Topology, topology, discover, volumes };
