import Foundation

// Regression test for the cleanup hang of 2026-11-24: macOS keeps a few folders in the user's
// temporary folder under System Integrity Protection (file flags "sunlnk"/"restricted").
// Nobody can remove those, not even with the administrator password, so Finder never finishes
// the request and the app waited on it. They must not be offered, and never be handed to Finder.
// Run: bash tools/run-tests.sh

func fileFlags(_ path: String) -> UInt32 {
    var info = stat()
    return lstat(path, &info) == 0 ? info.st_flags : 0
}
let protectedBits = UInt32(SF_NOUNLINK | SF_RESTRICTED)

var failures = 0
let tmp = NSTemporaryDirectory()
let protectedInTemp = ((try? FileManager.default.contentsOfDirectory(atPath: tmp)) ?? [])
    .map { tmp + $0 }
    .filter { fileFlags($0) & protectedBits != 0 }
print("System-protected items in the temporary folder: \(protectedInTemp.count)")
if protectedInTemp.isEmpty { print("NOTE: nothing to test against on this Mac.") }

for path in CleanupScanner.scanAll().flatMap({ $0.items }).map({ $0.url.path }) where fileFlags(path) & protectedBits != 0 {
    print("FAIL: offered for removal although system-protected: \(path)")
    failures += 1
}

// Asked directly, the remover must refuse at once instead of asking Finder.
if let path = protectedInTemp.first {
    let start = Date()
    let report = Remover.moveToTrash([URL(fileURLWithPath: path)])
    if report.failed != [path] || !report.trashed.isEmpty || Date().timeIntervalSince(start) > 2
        || !FileManager.default.fileExists(atPath: path) {
        print("FAIL: the remover did not refuse a system-protected item at once: \(path)")
        failures += 1
    }
}

// "Possible caches": folders are found by name in a made-up home folder. Known items, folders
// inside or around them, the Trash, Apple's folders, links and too-deep folders must not appear.
do {
    let fm = FileManager.default
    let fakeHome = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
        .appendingPathComponent("peeler-test-home-\(getpid())")
    defer { try? fm.removeItem(at: fakeHome) }
    let folders = [
        ".tool/cache",                                      // found
        ".tool/sub/http-cache",                             // found (two levels down)
        ".tool/a/b/cache",                                  // too deep
        ".pub-cache/hosted",                                // found as ~/.pub-cache
        ".npm/_cacache/content",                            // known
        ".cache/thing",                                     // known (its entries are offered)
        ".Trash/cache",                                     // never
        "Documents/cache",                                  // not a hidden folder
        "Library/Application Support/Editor/CachedData",    // found
        "Library/Application Support/Editor/User/settings", // no "cache" in the name
        "Library/Application Support/AddressBook/cache",    // Apple's folder
        "Library/Application Support/com.apple.thing/Cache" // Apple's folder
    ]
    for folder in folders {
        try? fm.createDirectory(at: fakeHome.appendingPathComponent(folder), withIntermediateDirectories: true)
    }
    try? fm.createSymbolicLink(at: fakeHome.appendingPathComponent(".tool/linked-cache"),
                               withDestinationURL: fakeHome.appendingPathComponent("Documents"))
    let real = realpath(fakeHome.path, nil)     // the temporary folder is reached through a link
    let home = real.map { String(cString: $0) } ?? fakeHome.path
    free(real)
    let found = CleanupScanner.cacheNamedFolders(home: home, known: [home + "/.npm/_cacache", home + "/.cache"])
        .map { String($0.path.dropFirst(home.count + 1)) }.sorted()
    let expected = [".pub-cache", ".tool/cache", ".tool/sub/http-cache",
                    "Library/Application Support/Editor/CachedData"]
    if found != expected {
        print("FAIL: possible caches found \(found), expected \(expected)")
        failures += 1
    }
}

// Every known developer cache found on this Mac must carry its note (what removing it means).
for category in CleanupScanner.scanAll() where category.id == "devCaches" {
    let home = NSHomeDirectory()
    for item in category.items where !item.url.path.hasPrefix(home + "/.cache/") && item.note == nil {
        print("FAIL: known developer cache without a note: \(item.url.path)")
        failures += 1
    }
    print("Known developer caches with a note on this Mac: \(category.items.filter { $0.note != nil }.count)")
}

print(failures == 0 ? "PASS" : "FAILED: \(failures)")
exit(failures == 0 ? 0 : 1)
