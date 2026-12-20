import std.fs;
import std.io;
import std.linux;
import storage;

def space(unit: long, blocks: long, free: long, avail: long) -> storage.Usage? {
    if (blocks == 0) { return none; };
    match fs.space_from_blocks(unit, blocks, free, avail) {
        fs.SpaceInfo info => some(info.value),
        io.Err => none
    }
};

def describe(e: io.Error) -> str {
    let detail = if (e.code == -13 || e.code == -1) { "permission denied" }
        else if (e.code == -40) { "symlink refused" }
        else if (e.code == -2) { "path missing" }
        else { "error " + e.code as str };
    e.operation + ": " + detail
};

def measure(file: fs.File, id: long) -> storage.Reading {
    match linux.mount_id(file) {
        io.Err e => { return { usage: none, reason: describe(e.error) }; },
        io.Count m => {
            if (m.value != id) { return { usage: none, reason: "mount ID mismatch" }; };
        }
    };
    match fs.space(file) {
        io.Err e => { return { usage: none, reason: describe(e.error) }; },
        fs.SpaceInfo info => {
            if (info.value.total > 0) { return { usage: some(info.value), reason: "" }; };
        }
    };
    { usage: none, reason: "empty space counters" }
};

def probe(mounts: [storage.Mount]) -> storage.Reading {
    let result: storage.Reading = { usage: none, reason: "usage unavailable" };
    for m in mounts {
        match linux.open_path(m.path) {
            io.Err e => { result.reason = describe(e.error); },
            fs.Opened f => {
                result = measure(f.value, m.id);
                if let some(err) = fs.close(f.value) {
                    result = { usage: none, reason: describe(err) };
                };
                if (result.usage != none) { return result; };
            }
        };
    };
    result
};

// The worker owns its result list after timeout. Only the caller writes
// readings to volumes, so a late completion cannot alter a rendered report.
def collect_remote(remotes: [storage.Volume], read: ([storage.Mount]) -> storage.Reading, budget_ms: long) {
    if (len(remotes) == 0) { return; };
    let done: [storage.Reading] = [];
    let guard = mutex();
    let ready = sem(0);
    let deadline = clock_us() + budget_ms * 1000;
    let worker = spawn {
        for remote in remotes {
            let reading = read(remote.mounts);
            lock guard { done += reading; };
        };
        post ready;
        0
    };
    if (wait_for(ready, max(0, (deadline - clock_us()) / 1000))) { join worker; };
    lock guard {
        for i in 0..len(remotes) {
            if (i < len(done)) { remotes[i].reading = done[i]; }
            else { remotes[i].reading = { usage: none, reason: "quota timed out" }; };
        };
    };
};

def collect(volumes: [storage.Volume]) {
    let remotes: [storage.Volume] = [];
    for v in volumes {
        if (v.kind == "fuse.rclone") { remotes += v; }
        else { v.reading = probe(v.mounts); };
    };
    collect_remote(remotes, probe, 1200);
};

export { space, probe, collect, collect_remote };
