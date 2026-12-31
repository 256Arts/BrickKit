# BrickKit

Swift packages for LEGO® apps built on BrickLink data, for iPhone, iPad, Mac and Vision Pro (iOS/macOS/visionOS 26, Swift 6).

| Library | What it does | Depends on |
|---|---|---|
| **BrickCore** | The catalog (`BrickLink.Catalog`, our own memory-mapped [BKCT format](Catalog.md)) and its search, `CatalogStore` + the `CatalogSource` protocol, price guides (`PriceGuideCache` + the `PriceGuideProvider` protocol), item pictures, exchange rates | — |
| **BrickInventoryTools** | Lots and inventories: undoable edits, filters, merging, part-out, pricing strategies, store sync, `.bsx` / BrickLink XML / CSV | BrickCore |
| **BrickCatalog** | `PublishedCatalogSource`: downloads our published catalog | BrickCore |
| **BrickLinkAPI** | BrickLink's official Store API (OAuth 1.0a with the member's own keys): catalog, price guides (`StoreAPIPriceGuideProvider`), store inventory, orders | BrickCore |
| **BrickLinkWeb** | bricklink.com pages with no API, read in a hidden `WebPage`: monthly sales history, part-out value; a browser-like `HTMLFetcher` | BrickCore |
| **BrickOwl** | Read-only personal collection request and explicit field mapping | BrickCore, BrickInventoryTools |
| **BrickWorkspace** | The app layer: `Workspace` (iCloud library, documents with undo, BrickLink working copies), `BrickLinkAccount` over any `AccountService` (+ an offline demo), orders and fulfillment, pick progress, the action layer, App Intents and a local MCP server | BrickCore, BrickInventoryTools, BrickOwl |
| **BrickLinkAPIAccount** | `BrickLinkAPIAccountService`: a BrickWorkspace account over the official Store API (store inventory, orders) | BrickLinkAPI, BrickWorkspace |

Apps pick their data sources: a `CatalogStore` takes any `CatalogSource`, a `PriceGuideCache` any `PriceGuideProvider`.

```swift
let catalog = CatalogStore(source: PublishedCatalogSource(baseURL: catalogReleasesURL))
let client = BrickLinkAPIClient(credentials: credentials) // from the Keychain
let priceGuides = BrickLink.PriceGuideCache(provider: StoreAPIPriceGuideProvider(client: client))
```

Run `swift test`.

## Collection imports

`BrickLink.CollectionImport.preview` recognizes Rebrickable `Set Number,Quantity,Includes Spares,Inventory ID`
and `Part,Color,Quantity` exports. Brickset sets use `Number` + `Variant` and `QtyOwned`, not the public
`OwnCount`; figures use `MinifigNumber` and `QtyOwnedLoose`. Use `confirmedLists` to require a decision
on potentially aggregate quantities. A missing condition is `.any` (BSX `X`). An unresolved external
reference keeps its source and IDs and is excluded from stock matching until corrected.

Offline item and color identifiers come from [Rebrickable's downloads](https://rebrickable.com/downloads/).
Refresh with `python3 Scripts/generate-rebrickable-mapping.py`. The tests link to public examples of the
CSV headers and use synthetic quantities. The [Brick Owl](https://www.brickowl.com/api_docs) client
decodes the collection's BOID (including the color suffix), quantity and condition automatically.
Tests use synthetic values in the verified response shape. The client never writes to the provider.

## License

MIT; see [LICENSE](LICENSE).

All data from [bricklink.com](https://www.bricklink.com) is owned by BrickLink. BrickLink and LEGO are trademarks of
the LEGO Group, which does not sponsor, authorize or endorse this software.
