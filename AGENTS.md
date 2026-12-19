# BrickKit

MIT Swift packages (iOS/macOS/visionOS 26, Swift 6) shared by Jayden's LEGO apps: Brick Hub (`../Brick Hub`, App Store), its GPL BrickStock build
(via `../BrickStoreKit`), and Brick Deals. Verify: `swift test`, and
`xcodebuild -scheme BrickKit-Package -destination generic/platform=iOS build`.

## Rules

- **No GPL code.** Never copy from `../BrickStore` (rgriebl/brickstore) or `../BrickStoreKit`. Anything BrickStore-specific
  (its database, BrickStore-token sign-in, affiliate API key) belongs in BrickStoreKit, behind BrickCore's protocols.
- App Store apps link only these packages, so nothing here may impersonate another app (client ids, user agents, keys).
- Data sources are separate libraries implementing BrickCore protocols (`CatalogSource`, `PriceGuideProvider`);
  features (BrickInventoryTools) depend on BrickCore only. A new source (Brick Owl, Rebrickable) = a new library.
- One namespace: catalog/inventory types are `BrickLink.*` (avoids SwiftUI `Color`). Tests use Swift Testing.

## Libraries

- **BrickCore**: `Catalog` reads BKCT ([Catalog.md](Catalog.md)) in place from an mmap: `Item` is a handle (catalog + index)
  over a 24-byte record; colors/categories/types/changelogs decode eagerly. Release load ~10 ms, +3 MB for 212k items.
  `CatalogWriter` builds files (items appended sorted). `CatalogStore` (@Observable) loads + updates via a `CatalogSource`;
  `ConditionalDownload` does ETag/Last-Modified revalidation + atomic validated swaps. Caches: `TieredCache` (internal) = `MemoryCache` LRU → `DiskStore`
  (one file per entry in `Caches/BrickKit/<Pictures|PriceGuides>/`, SHA-256 key name, mod date = fetched, empty file =
  remembered miss, access date → LRU `trim`) → `CacheFetcher` via `BatchQueue` (batches fill while earlier ones are in
  flight, one partition per batch, urgent requests jump the queue; no timers). `PictureCache`/`PriceGuideCache` are thin
  wrappers (PNG / JSON files); price guides batch up to the provider's `maxBatchSize`, partitioned by VAT type,
  `FetchError.noProvider` without one, `nil` when the provider has none. Keys are `(type, id, color[, vat])` values, not
  catalog indexes, so caches survive catalog swaps. `SharedFetches` dedups concurrent loads; a cancelled caller
  detaches, the fetch is cancelled when nobody waits. Downloaded pictures get their border-connected white made transparent
  (`BackgroundRemoval.swift`); interior white (white parts) stays opaque. `SearchQuery` tokenizes every search field (each
  domain resolves its own field names); `CatalogIndex` scans folded item text (`id:`/`name:`/`year:` fields, part color codes).
- **BrickInventoryTools**: `Lot`, `Inventory`, `InventoryEdit` (one operation layer for UI, intents, MCP), `Filter`,
  match-and-combine engine, part-out, `PricingStrategy`, `StoreSync`, `.bsx`/BrickLink XML/CSV, `XMLReader`/`XMLWriter`.
  - `BrickLink.Lot` (value type, `id` = session identity) + `Inventory` (lots, currency, difference base keyed by lot id).
    `Lot.reference` is `.resolved(Item, ColorChoice)` or `.unresolved(RawReference)` (raw ids/names kept for round trips);
    `ColorChoice` = `.any` (wanted/Build lots; written as an omitted `COLOR`) or `.color`, colorless items use color 0.
    `Catalog.resolve(_:asOf:allowsAnyColor:)` (BrickCore, changelog-aware) turns raw into a `Reference`. Tiers are `TierPrices`
    (always three); setters clamp (sale 0...99, bulk ≥ 1, money finite ≥ 0).
  - Files: one field table per format, read and written by walking it — `BSXField.all` (`BSXFormat.swift`), `BrickLinkXMLField.all`
    (`BrickLinkXMLFormat.swift`, per-document membership), `CSV.Column` (`CSVFormat.swift`, `.field(LotField)` + header synonyms,
    values via `LotField` setters; element ids via BrickCore `PartColorCodes`, shared with `CatalogIndex`); shared `LotDraft`/`FieldText` in `FileFields.swift`. `.bsx` output is byte-identical to the
    established format (element order, omitted defaults, `%.3f`/`%.4f`; `Fixtures/*.bsx`). BrickLink XML follows BrickLink's
    upload docs in table order; mass update = `Row.isChanged` columns, signed `QTY`, `<DELETE>Y</DELETE>` for removed/sold-out lots.
  - Table model: `LotField` (titles, sort, filter text, setters), `Inventory.Row` (lot + index + base),
    `LotComparator` (ties keep inventory order both ways), `Statistics` (sums of column values; lots without weight, needing
    attention, changed, incomplete), `Lot.listingProblems` (`ListingProblem` → `errorFields`, `Row.attention`),
    `LotField.storeFields`/`trackedFields` + `hasChanged(from:to:)` (money in millionths) → `Row.differenceFields`, `isChanged(_:)`, `baseRow`. `Filter` = BrickCore `SearchQuery.Term<LotField>`: words, `"phrases"`, `-exclusion`, `field:value`/`field=value`/`qty>5`, all `and`; enum choices list/sort in declaration order, ties keep inventory order.
  - Purpose: `Inventory.recordedPurpose` (`Purpose` attribute on `<Inventory>`) else `inferredPurpose` (lot ids → Store,
    else Collection). New inventories = Collection; `XMLImport.purpose` (store/lot ids → Store, wanted fields → Build, order →
    Purchase); `saveToLibrary` records it; `Workspace.purpose(for:)` for BrickLink sources (received orders → Store).
    `Lot.have` (`<Have>`, wanted-list `QTYFILLED`) isn't a store change but counts for `hasChanges`. Both are ignored by other `.bsx` readers.
  - Edits: `BrickLink.InventoryEdit` (Codable enum) is the one operation layer for the app, App Intents and MCP: generic
    `modify(field:operation:lots:)` (set/add/scale/percent/divideExactly/round/relative; limits on
    `LotField.numberLimits`, checked for every lot first), `assign` (per-lot numbers), `editText`, `set([LotValue])`, `replace([Lot])`,
    `group` (atomic). Decode with `userInfo[.brickLinkCatalog]` to resolve items/colors; lots encode only non-default fields.
    `Inventory.apply(_:)` is pure; `InventoryDocument.apply(_:)` wraps it in one snapshot undo step (none if nothing changed; throws before changing anything). Async helpers fetch price guides / `ExchangeRateStore` first (they live in BrickStoreKit's `InventoryDocument+Edits`).
    Combining: one `Lot.MatchKey` (type/item id, color or any, condition, sub-condition, status, set role) drives consolidate,
    add-with-consolidation, copyFields, subtract and part-out (`LotMatching.swift`, ordered counts in `Tally`). `MergePolicy`
    = per-field `MergeMode`; a field's modes follow from its `MergeKind`, derived from the stored value's type. Quantities/have
    are added by the edit layer (`InventoryCombine.swift`), never the policy. Part-out: `partOut(color:options:)` walks the catalog
    into an internal `Tally`; `PartOutOptions.inclusions` (`.extras`, …) picks what's added, `extraStatus` the extras' status. Tags/locations in `LotTags.swift`.
- **BrickCatalog**: `PublishedCatalogSource` (`catalog-v2.bkct.xz`, a GitHub release asset: `.github/workflows/publish-catalog.yml` builds weekly
  from Rebrickable into release tag `catalog`). Built by `brick-catalog` (below).
- **BrickCatalogBuilder** + `brick-catalog` (executable): `CatalogBuilder` turns Rebrickable's CSV downloads (rebrickable.com/downloads; commercial use OK, credit Rebrickable) into a `CatalogWriter`, re-keyed to BrickLink ids via `color_mappings`/`part_mappings`/`set_mappings` (unmapped parts keep Rebrickable's id; colors without a BL id are dropped). Only P/S/M items, no weights, no changelog. `brick-catalog build <folder> [-o f] [--compress] [--compare other.bkct] [--lookup P3001]`. **Never build from BrickLink downloads/API data: its terms forbid redistribution.**
- **CatalogSupplement** (BrickCore): what this device fetched from BrickLink (`BrickLinkAPI`'s `CatalogSupplementFetcher`: `item` for
  name/weight/category/year, `subsets` for their inventories; 500 calls/day own budget, misses remembered 30 days)
  — never published (BrickLink terms). Truth = `Supplement/entries.json`; a small BKCT is derived per base catalog (same color/category/type
  tables, copies of the base items its inventories use) and attached as `Catalog.supplement`. `Catalog.item(typeID:id:)` tries the file, then
  the supplement. Only items the file lacks entirely are fetched, never a base item's missing weight (it would burn the daily calls). `CatalogStore(supplement:)` attaches on
  load/update; `BrickLinkAPIAccountService(supplement:)` fetches unresolved items on import (≤100) and `fillCatalogGaps(for:catalog:)` the rest:
  apps pass that to `Workspace(catalogGaps:)`, which runs it after each document load (signed in, not demo; `fillCatalogGaps(in:)` after adding
  imported lots) and then `InventoryDocument.resolveUnresolvedLots(in:)` (no undo step, nothing to save).
  Supplement items aren't searchable and aren't `==` to a base item of the same id.
- **BrickLinkAPI**: `BrickLinkAPIClient` (actor) signs with `OAuth1` (one-legged, member's 4 tokens; 5,000 calls/day).
  Price guide naming trap: here `unit_quantity` = lots, `total_quantity` = items (the affiliate API is the reverse).
  `StoreAPIPriceGuideProvider` = 4 requests per price guide.
- **BrickWorkspace**: the apps' shared layer, moved from BrickStoreKit (original code) or written clean-room (actions, MCP,
  account models, demo). `Workspace` (catalog store + injected price guide provider + `BrickLinkAccount`, library, recents,
  `.bsx` working copies of BrickLink sources, `InventoryDocument` with snapshot undo/autosave). `BrickLinkAccount` (@Observable,
  single-flight downloads, order cache) talks through `AccountService` (one string credential in a `CredentialStore`;
  `features` gate carts/wanted lists/contacts; `signInForm` drives the app's sign-in view). `DemoAccountService` = offline demo
  ("demo"), `DemoSwitchingAccountService` routes "demo" to it. Orders: `setStatus(_:of:)` (`.orderStatus`), `feedback(for:)` /
  `leaveFeedback` (`.feedback`); `account.automaticFeedback` (`AutomaticFeedback.swift`: trigger shipped/received/buyer's feedback,
  only orders changed since `since`, ≤20 per run, 60-day window) runs after each order download and status change, looking each
  order's feedback up first (another device may have left it); `feedback.plist` next to the order cache. `WorkspaceActions` (`workspace.actions`) is the one layer behind
  App Intents (`BrickWorkspaceAppIntents`) and the MCP server (`MCPService`, loopback Streamable HTTP, `MCPPermissions`).
- **BrickLinkAPIAccount**: `BrickLinkAPIAccountService` (actor): credential = JSON `BrickLinkCredentials`; orders list in/out ×
  filed, details cached per session until status/total change (address from `shipping.address`); store currency from orders.
  BrickLink's 400/403/409/422 explanations become `AccountError.refused(reason)`.
- **BricksetWeb** (also exposed through BrickLinkWeb): `BricksetDeals.fetch(country:)` reads up to two Amazon deals pages via SwiftSoup. Only replace cached results on success.
- **BrickLinkWeb**: `BrickLinkPage` loads pages in a hidden `WebPage` (bot challenge needs JS; cookies shared per session)
  and polls a script. `SalesHistoryStore` (catalogPG.asp, cached a day), `PartOutValue` (catalogPOV.asp, USD).
  Scraping is for data with no API; prices stay on price guide APIs.

## Provenance

Clean-room rewrite done 2026-12-10: every file flagged by the Dec 2026 audit (code translated from GPL BrickStore) was
deleted and rewritten from behaviour/spec, and an independent re-audit of all of `Sources` against `../BrickStore` plus a
token n-gram scan against `../BrickStoreKit` found nothing translated. Remaining parallels are facts, kept on purpose: the
`.bsx` format, BrickLink's upload/API formats and listing rules, the BKCT layout mirroring BrickStore's data model, and
`XMLWorkarounds` (BrickLink API quirks). Keep it clean: never read BrickStore/BrickStoreKit source while writing code here,
and no comments naming BrickStore internals.
2026-12-13: BrickWorkspace's Documents/ and Account/{BrickLinkAccount,Credentials,PickProgress,Fulfillment}, and
AppIntents/, were moved from BrickStoreKit after an audit against `../BrickStore` found them original (owner-written, not
translated). Everything BrickStoreKit had that was translated (order/cart/wanted-list parsers, the MCP tools and action layer,
the country table) stayed there; its replacements here were written clean-room.
