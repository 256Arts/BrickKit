# BrickKit

Swift packages for LEGO® apps built on BrickLink data, for iPhone, iPad, Mac and Vision Pro (iOS/macOS/visionOS 26, Swift 6).

| Library | What it does | Depends on |
|---|---|---|
| **BrickCore** | The catalog (`BrickLink.Catalog`, our own memory-mapped [BKCT format](Catalog.md)) and its search, `CatalogStore` + the `CatalogSource` protocol, price guides (`PriceGuideCache` + the `PriceGuideProvider` protocol), item pictures, exchange rates | — |
| **BrickInventoryTools** | Lots and inventories: undoable edits, filters, merging, part-out, pricing strategies, store sync, `.bsx` / BrickLink XML / CSV | BrickCore |
| **BrickCatalog** | `PublishedCatalogSource`: downloads our published catalog | BrickCore |
| **BrickLinkAPI** | BrickLink's official Store API (OAuth 1.0a with the member's own keys): catalog, price guides (`StoreAPIPriceGuideProvider`), store inventory, orders | BrickCore |
| **BrickLinkWeb** | bricklink.com pages with no API, read in a hidden `WebPage`: monthly sales history, part-out value; a browser-like `HTMLFetcher` | BrickCore |
| **BrickWorkspace** | The app layer: `Workspace` (iCloud library, documents with undo, BrickLink working copies), `BrickLinkAccount` over any `AccountService` (+ an offline demo), orders and fulfillment, pick progress, the action layer, App Intents and a local MCP server | BrickCore, BrickInventoryTools |
| **BrickLinkAPIAccount** | `BrickLinkAPIAccountService`: a BrickWorkspace account over the official Store API (store inventory, orders) | BrickLinkAPI, BrickWorkspace |

Apps pick their data sources: a `CatalogStore` takes any `CatalogSource`, a `PriceGuideCache` any `PriceGuideProvider`.

```swift
let catalog = CatalogStore(source: PublishedCatalogSource(baseURL: catalogReleasesURL))
let client = BrickLinkAPIClient(credentials: credentials) // from the Keychain
let priceGuides = BrickLink.PriceGuideCache(provider: StoreAPIPriceGuideProvider(client: client))
```

Run `swift test`.

## License

MIT; see [LICENSE](LICENSE).

All data from [bricklink.com](https://www.bricklink.com) is owned by BrickLink. BrickLink and LEGO are trademarks of
the LEGO Group, which does not sponsor, authorize or endorse this software.
