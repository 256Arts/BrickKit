# BrickKit

MIT Swift packages (iOS/macOS/visionOS 26, Swift 6) shared by Jayden's LEGO apps: BrickStock (GPL, via `../BrickStoreKit`), the
planned all-in-one App Store app, and Brick Deals. Verify: `swift test`, and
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
  `ConditionalDownload` does ETag/Last-Modified revalidation + atomic validated swaps. `PriceGuideCache` batches up to the
  provider's `maxBatchSize`, one VAT type per batch; `FetchError.noProvider` without one. Caches live in `Caches/BrickKit`.
  `PictureCache` / `PriceGuideCache` actors: memory LRU → SQLite `DiskCache` → network. Keys are `(type, id, color[, vat])`
  values, not catalog indexes, so caches survive catalog swaps. `SharedFetches` dedups concurrent loads; a cancelled caller
  detaches, the fetch is cancelled when nobody waits. Downloaded pictures get their border-connected white made transparent
  (`BackgroundRemoval.swift`); interior white (white parts) stays opaque.
- **BrickInventoryTools**: `Lot`, `Inventory`, `InventoryEdit` (one operation layer for UI, intents, MCP), `Filter`,
  `LotMerge`, part-out, `PricingStrategy`, `StoreSync`, `.bsx`/BrickLink XML/CSV, `XMLReader`/`XMLWriter`.
  - `BrickLink.Lot` (value type, `id` = session identity) + `Inventory` (lots, currency, difference base keyed by lot id).
    Unresolved items/colors keep their raw refs in `Lot.incomplete`; `Catalog.resolve` resolves them (changelog-aware).
  - `.bsx` and BrickLink XML writers match the established `.bsx`/BrickLink output byte for byte (fixture tests live in BrickStoreKit).
  - Table model: `LotField` (titles, sort, filter text, setters), `Inventory.Row` (lot + index + base),
    `LotComparator`, `Statistics` (incl. `Lot.errorFields` from `ListingRule.all` / `Row.differenceFields`, per-cell `Row.isChanged(_:)` + `baseRow`). `Filter.parse`: `field:value`/`qty>5` shorthand, unquoted multi-word tokens, implicit `and`.
  - Purpose: `Inventory.recordedPurpose` (`Purpose` attribute on `<Inventory>`) else `inferredPurpose` (lot ids → Store,
    else Collection). New inventories = Collection; `XMLImport.purpose` (store/lot ids → Store, wanted fields → Build, order →
    Purchase); `saveToLibrary` records it; `Workspace.purpose(for:)` for BrickLink sources (received orders → Store).
    `Lot.have` (`<Have>`, wanted-list `QTYFILLED`) isn't a store change but counts for `hasChanges`. Both are ignored by other `.bsx` readers.
  - Edits: `BrickLink.InventoryEdit` (enum) is the one operation layer for the app,
    App Intents and MCP. `Inventory.apply(_:)` is pure; `InventoryDocument.apply(_:)` wraps it in one snapshot undo step (none if
    nothing changed; throws before changing anything). Async helpers fetch price guides / `ExchangeRates` (ECB + FloatRates) first (they live in BrickStoreKit's `InventoryDocument+Edits`).
    Merging (`LotMerge.swift`: `MergeRule.table` per field; quantities are summed by the edit, not the policy), part-out (`Item.partOut`) and `CSVImport` live alongside.
- **BrickCatalog**: `PublishedCatalogSource` (`catalog-v2.bkct.xz`). The pipeline that builds our catalog doesn't exist yet.
- **BrickLinkAPI**: `BrickLinkAPIClient` (actor) signs with `OAuth1` (one-legged, member's 4 tokens; 5,000 calls/day).
  Price guide naming trap: here `unit_quantity` = lots, `total_quantity` = items (the affiliate API is the reverse).
  `StoreAPIPriceGuideProvider` = 4 requests per price guide.
- **BrickLinkWeb**: `BrickLinkPage` loads pages in a hidden `WebPage` (bot challenge needs JS; cookies shared per session)
  and polls a script. `SalesHistoryStore` (catalogPG.asp, cached a day), `PartOutValue` (catalogPOV.asp, USD).
  Scraping is for data with no API; prices stay on price guide APIs.

## Provenance

Clean-room audit done: every file is independently written, so the package is MIT.
