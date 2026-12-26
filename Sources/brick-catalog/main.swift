import BrickCatalog
import BrickCatalogBuilder
import BrickCore
import Foundation

/// `brick-catalog build <download folder> [-o catalog-v2.bkct] [--ldraw-parts] [--compress] [--compare other.bkct] [--lookup P3001]`
/// (`--lookup L3001.dat` looks an LDraw part up)
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(1)
}

var args = Array(CommandLine.arguments.dropFirst())
guard args.first == "build", args.count >= 2 else {
    fail("usage: brick-catalog build <Rebrickable download folder> [-o catalog.bkct] [--ldraw-parts] [--compress] [--compare other.bkct] [--lookup P3001]")
}
args.removeFirst()
let folder = URL(filePath: args.removeFirst())
var output = URL(filePath: BrickLink.Catalog.fileName)
var compress = false
var ldrawParts = false
var compare: URL?
var lookups: [String] = []
while !args.isEmpty {
    switch args.removeFirst() {
    case "-o": output = URL(filePath: args.removeFirst())
    case "--compress": compress = true
    case "--ldraw-parts": ldrawParts = true
    case "--lookup": lookups.append(args.removeFirst())
    case "--compare": compare = URL(filePath: args.removeFirst())
    default: fail("unknown option")
    }
}

do {
    let (writer, report) = try CatalogBuilder(directory: folder, includesLDrawParts: ldrawParts).build()
    try writer.write(to: output)
    let counts = report.itemCounts.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", ")
    print(CatalogBuilder.attribution)
    print("Wrote \(output.path()): \(report.colors) colors, \(report.categories) categories, \(report.pccs) part color codes, "
          + "\(report.inventoryLots) inventory lots; items \(counts)")
    print("unmapped parts (kept Rebrickable id): \(report.unmappedParts), minifigs: \(report.unmappedMinifigs); dropped lots: \(report.droppedLots); "
          + "colors without a BrickLink id: \(report.droppedColors.joined(separator: ", "))")
    if ldrawParts {
        print("LDraw parts: \(report.ldrawParts[.brickLink] ?? 0) with a BrickLink id, \(report.ldrawParts[.rebrickableOnly] ?? 0) with only a Rebrickable id, "
              + "\(report.ldrawParts[.ambiguous] ?? 0) ambiguous; skipped mappings: \(report.skippedLDrawMappings)")
    }
    if let compare {
        let other = try BrickLink.Catalog(contentsOf: compare), ours = try BrickLink.Catalog(contentsOf: output)
        func tally(_ c: BrickLink.Catalog) -> [Character: Int] {
            var result: [Character: Int] = [:]
            for item in c.items { if let t = item.itemTypeID { result[t, default: 0] += 1 } }
            return result
        }
        let a = tally(ours), b = tally(other)
        for key in Set(a.keys).union(b.keys).sorted() { print("\(key): ours \(a[key] ?? 0), other \(b[key] ?? 0)") }
    }
    if !lookups.isEmpty {
        let catalog = try BrickLink.Catalog(contentsOf: output)
        let ldraw = try catalog.ldrawPartMap()
        for key in lookups {
            if key.first == "L" {
                let entry = ldraw?.entry(for: String(key.dropFirst()))
                let candidates = entry?.candidates.map { "\($0.partID) (\($0.idSource), via Rebrickable \($0.rebrickableID)\($0 == entry?.defaultCandidate ? ", default" : ""))" } ?? []
                print("\(key): \(entry.map { "\($0.status)" } ?? "not found") \(candidates.joined(separator: ", "))")
                continue
            }
            if let type = key.first, let item = catalog.item(typeID: type, id: String(key.dropFirst())) {
                print("\(key): \(item.name), \(item.yearReleased.map(String.init) ?? "-"), colors \(item.knownColors.count), "
                      + "consists of \(item.consistsOf.count), appears in \(item.appearsIn().reduce(0) { $0 + $1.entries.count })")
            } else { print("\(key): not found") }
        }
    }
    if compress {
        let destination = output.deletingLastPathComponent().appending(path: PublishedCatalogSource.assetName)
        try PublishedCatalogSource.compress(output, to: destination)
        print("Compressed to \(destination.path())")
    }
} catch {
    fail("error: \(error.localizedDescription)")
}
