import Foundation

enum SearchVisibility: String, CaseIterable, Identifiable, CustomStringConvertible, Preferences.Serializable {
  case always
  case duringSearch

  var id: Self { self }

  var description: String {
    switch self {
    case .always:
      return NSLocalizedString("SearchVisibilityAlways", tableName: "AppearanceSettings", comment: "")
    case .duringSearch:
      return NSLocalizedString("SearchVisibilityDuringSearch", tableName: "AppearanceSettings", comment: "")
    }
  }
}
