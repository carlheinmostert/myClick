import Foundation

/// The shared model behind the two exposure-pill surfaces (Clicks UX pass items 4/5): the Family
/// screen's person cards (a pill per real Click each person is opted into) and the Clicks list's rows
/// (a pill per one of the caller's people opted into that Click). Both read the SAME flat rows from
/// `list_my_people_click_exposure` (migration 0018) and slice them differently — by person, by Click —
/// so there is one read, not two.
///
/// **Fail soft, never blank.** The pills are a calm secondary detail on a screen that already works
/// without them (the roster and the Clicks list both render from their own loads). A failed exposure
/// read therefore must NOT blank or block either screen: it keeps the last-good map and silently leaves
/// it as-is. This is NOT a load-bearing feature failing silently — the load-bearing data (roster, Click
/// list) has its own fail-loud path; this is a decorative overlay whose absence reads as "not shared
/// anywhere real", which is the correct calm default. (Aligned with `ClicksListModel`'s "keep last-good
/// on a blip", minus the error banner, because there is no banner surface for a per-row pill.)
@MainActor
final class PeopleExposureModel: ObservableObject {
    /// The flat exposure rows from the last successful load (empty before the first, or when the caller
    /// has shared no one into any real Click). The two computed slices below derive from this.
    @Published private(set) var rows: [PersonClickExposureRow] = []
    @Published private(set) var hasLoaded = false

    private let api: PeopleExposureReadApi

    init(api: PeopleExposureReadApi = Backend.api) {
        self.api = api
    }

    func load() async {
        do {
            rows = try await api.listMyPeopleClickExposure()
        } catch {
            // Fail soft: keep the last-good map (or stay empty), so neither host screen blanks on a blip.
            // The pills are decorative; the load-bearing data on both screens has its own fail-loud path.
        }
        hasLoaded = true
    }

    // MARK: - Item 4 slice — by person (Family-screen person cards)

    /// The real Clicks one person (by id) is opted into, ordered as the read returned them (by Click
    /// creation). Empty ⇒ the person is in no real Click; the card shows the calm "Only in My Family"
    /// state. Used by `RosterListView`'s person row.
    func clicks(forPerson personID: UUID) -> [PersonClickExposureRow] {
        rows.filter { $0.personID == personID }
    }

    // MARK: - Item 5 slice — by Click (Clicks-list rows)

    /// The caller's own people opted into one Click (by id), ordered by person name. Empty ⇒ the caller
    /// has shared no one into this Click; the row shows "No one of yours here yet". Used by
    /// `ClicksListView`'s Click row.
    func people(inClick clickID: UUID) -> [PersonClickExposureRow] {
        rows.filter { $0.clickID == clickID }
            .sorted { $0.personName.localizedCaseInsensitiveCompare($1.personName) == .orderedAscending }
    }
}
