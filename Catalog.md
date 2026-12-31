# BKCT catalog format (version 2)

Read by `BrickLink.Catalog` (memory-mapped), written by `CatalogWriter`. Little endian throughout.
Strings are a `u32` byte count + UTF-8. Colors are 5 bytes: valid flag (`u8`, 0 = none), r, g, b, a.

## Header

`"BKCT"` · version `u32` · section count `u32` · reserved `u32` · then per section: tag `u32`, offset `u32`, size `u32`
(absolute offsets; files stay under 4 GB). Readers ignore unknown sections.

## Sections

| Tag | Contents |
|---|---|
| `META` | generation date (`f64` seconds since 1970) · latest changelog id `u32` · XML workaround flags `u32` (`XMLWorkarounds.rawValue`) |
| `COLR` / `LCOL` | count, then per color: id `u32`, name, LDraw id `i32`, rgb, type flags `u32` (`ColorType.rawValue`), popularity `f32` (negative = unknown), year from/to `u16`, LDraw color, LDraw edge color, luminance `f32`, particle min/max size `f32`, particle color, particle fraction / v-fraction `f32`. Sorted by id (`LCOL`: LDraw-only colors). |
| `CATG` | count, then id `u32`, name, year from/to/recency `u8` (years since 1900, 0 = unknown), inventory item-type mask `u8`. Sorted by id. |
| `TYPE` | count, then code `u8` (ASCII), name, flags `u8` (1 inventories, 2 colors, 4 weight, 8 sub-conditions), category count `u32` + indexes `u16` |
| `ICHG` | count, then id `u32`, julian day `u32`, from type+id, to type+id (e.g. `P3001old` → `P3001`) |
| `CCHG` | count, then id `u32`, julian day `u32`, from color id `u32`, to color id `u32` |
| `RELS` | count, then id `u32`, name, count `u32`. Sorted by id. |
| `DATA` | item strings and arrays, then relationship-match item lists (`u32` count + `u32` item indexes) |
| `RELM` | count, then id `u32`, relationship id `u32`, offset `u32` of its item list in `DATA`. Sorted by id. |
| `ITEM` | count, then 24-byte records sorted by (item type code, id bytes) — see below |
| `LDPT` | optional: which part each LDraw part file is — see below |

## Items

Record: id offset `u32`, name offset `u32`, arrays offset `u32` (all into `DATA`), weight `f32`, default color index `u16`
(`0xffff` none), item type index `u8` (`0xff` none), year from `u8`, year to `u8` (years since 1900; 0 = unknown / same as
from), 3 bytes padding.

At the arrays offset, eight arrays follow, each a `u32` count + elements:

1. appears in — 8 bytes: color index `u16`, quantity `u16`, item index `u32` (grouped by color)
2. consists of — 12 bytes: item index `u32`, color index `u16`, quantity `u16`, flags `u8` (1 extra, 2 alternate, 4 counterpart), alternate id `u8`, 2 padding
3. known color indexes — `u16`
4. category indexes — `u16` (main category first)
5. relationship match ids — `u16`
6. dimensions — 16 bytes: x, y, z `f32`, UTF-16 offset `u8` and length `u8` in the name, 2 padding
7. part color codes — 8 bytes: code `u32`, color index `u32` (sorted by code)
8. alternate ids — UTF-8 bytes (comma separated)

## LDraw parts

`LDPT` (`Catalog.ldrawPartMap()`, built with `brick-catalog build --ldraw-parts`) maps LDraw part files to this file's parts.
The published catalog has it. It's in the catalog, so the two always match; a catalog without the section has no map, and older
readers skip it.

Section version `u32` (1; ignore the section if it's another) · attribution · SHA-256 (hex) of the source `part_mappings.csv` ·
count `u32`, then per LDraw id, sorted by its bytes: id, status `u8`, candidate count `u32`, then per candidate: Rebrickable
id, part id, id source `u8`, flags `u8`.

- Status: 1 = one BrickLink part, 2 = one part that only has a Rebrickable id, 3 = ambiguous.
- Id source: 1 = BrickLink, 2 = Rebrickable's own id, which the catalog keeps for parts without a BrickLink mapping. Never
  send one to BrickLink.
- Flags: 1 = Rebrickable imports the LDraw id as this part, 2 = exports this part as the LDraw id, 4 = also imports the
  BrickLink id as this part, 8 = the catalog item mixes a BrickLink part with an unrelated part whose Rebrickable id is the same
  (don't trust its colors or name).

**Looking a part up.** Normalize the file name: trim whitespace, `\` → `/`, ASCII lowercase, drop a leading `parts/` and a trailing
`.dat`. A name that still has a `/` (subparts, primitives, `n/a`) isn't a part. Find the exact result in the section, then
the part id as a `P` item in `ITEM`. Part ids are case-sensitive.

**Rules**
- Only Rebrickable's mappings count: LDraw id → Rebrickable part → its BrickLink export id. BrickLink ids that aren't the export are
  the item's alternate ids, not candidates.
- A missing LDraw id is unknown. Never look it up as a part id: LDraw 32064a is Rebrickable 32064c.
- Every mapping row is a candidate, whichever way it goes. If they lead to different parts, or to the same id from different
  sources, the entry is ambiguous. This includes LDraw 3001, which Rebrickable also exports the old mold as.
- The one candidate with flag 1 (`defaultCandidate`) is Rebrickable's own reading. It's right for 3001, but for a file that
  covers several colors or prints it's just one of them, so use it for hints such as known colors, not for orders.
- Several LDraw ids can be one part (3626b and 3626c are both BrickLink 3626), so the map can't be reversed.
- Patterned LDraw parts and assemblies map only if they're listed; don't fall back to the plain part.

Coverage (December 2026 downloads, official LDraw library 2026-11): 14,865 LDraw ids: 14,597 BrickLink, 205 Rebrickable only,
63 ambiguous. BrickLink ids cover 49% of the library's 12,334 plain parts and 78% of its 8,215 patterned ones; 1,948 of the ids aren't in the
official library.

The data is Rebrickable's ([downloads](https://rebrickable.com/downloads/)); keep the attribution with anything made from it. No
LDraw, BrickLink or Studio files are used.

## Publishing

`PublishedCatalogSource` downloads `catalog-v2.bkct.xz` (xz, which checksums itself) with ETag/Last-Modified
revalidation; `PublishedCatalogSource.compress(_:to:)` makes that asset. Bump `Catalog.version` (and so the file and
asset names) for any incompatible change.
