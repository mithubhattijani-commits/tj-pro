/// Tombstone — emptied in v1.2.0 (plan §9 static check).
///
/// This file used to hold the pre-Unity native-ad card widget. It
/// has been unreferenced since the one-build (v1.1.0): nothing in
/// the app imports it (the home feed's native slot was removed with
/// the old ads SDK — Unity has no native equivalent in this setup),
/// and it pointed at an ads package the app no longer depends on.
/// All ads are Unity Ads now; see `unity_ads_service.dart` and
/// `widgets/banner_ad_widget.dart`.
///
/// The file is kept as a tombstone (no code) because the snapshot
/// push route cannot delete files from the repository.
library;
