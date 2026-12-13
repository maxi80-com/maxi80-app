/// A generic "Maxi'80" cover shown for a song that has no artwork of its own, and before any song has
/// played. Either one of the bundled covers or a seasonal cover downloaded from a campaign.
struct PlaceholderCover: Equatable, Sendable {
  /// The cover's identity: an asset name in the module bundle, or, for a downloaded seasonal cover,
  /// the image's `https://` URL (see `isRemote`).
  let imageName: String

  /// The bundled generic covers.
  static let all: [PlaceholderCover] = [
    PlaceholderCover(imageName: "NoCover-a"),
    PlaceholderCover(imageName: "NoCover-b"),
    PlaceholderCover(imageName: "NoCover-c"),
  ]

  /// A seasonal cover downloaded from `url`. Its `imageName` is the URL itself, which is how every
  /// consumer tells it from a bundled asset name (`isRemote`).
  static func remote(url: String) -> PlaceholderCover {
    PlaceholderCover(imageName: url)
  }

  /// Whether `imageName` is the URL of a downloaded cover rather than the name of a bundled asset.
  static func isRemote(_ imageName: String) -> Bool {
    imageName.hasPrefix("https://")
  }

  /// The cover to show when there is nothing to pick for yet — before the first song of a session.
  static let `default` = all[0]

  /// The cover shown before any song has played: the first campaign cover when a campaign is on,
  /// otherwise `default`.
  @MainActor
  static func initial(campaigns: CampaignCovers = .shared) -> PlaceholderCover {
    campaigns.covers.first ?? `default`
  }

  /// The covers a coverless song may be given: the downloaded covers of the active campaigns when
  /// there are any, otherwise the bundled generic ones. The bundled covers are never mixed in while a
  /// campaign is on. Every generic cover (the now slot's and every history entry's) comes from this
  /// pool, so a campaign needs no other hook.
  ///
  /// Resolved per call, not once, because campaigns arrive with the station response, well after the
  /// app's objects are built. The parameter exists only so tests can inject a store instead of
  /// mutating the process-wide one; production calls it bare.
  @MainActor
  static func pool(campaigns: CampaignCovers = .shared) -> [PlaceholderCover] {
    campaigns.covers.isEmpty ? all : campaigns.covers
  }

  /// The bundled cover shown in place of a downloaded one that fails to load later, for example after
  /// the URL cache was cleared while offline. Derived from the URL, so a given cover always falls back
  /// to the same bundled one.
  static func fallbackName(forRemote url: String) -> String {
    let sum = url.utf8.reduce(0) { ($0 + Int($1)) % 9973 }
    return all[sum % all.count].imageName
  }

  /// One cover at random from the pool. Call only where a coverless entry is *created*, never from a
  /// SwiftUI computed property: a roll during rendering would give the same song a new cover on every
  /// redraw.
  @MainActor
  static func random(campaigns: CampaignCovers = .shared) -> PlaceholderCover {
    pool(campaigns: campaigns).randomElement() ?? `default`
  }
}
