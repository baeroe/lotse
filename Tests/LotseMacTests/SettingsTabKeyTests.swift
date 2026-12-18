import LotseCore
import LotseMac
import Testing

/// Jeder Reiter ist über `open_settings` erreichbar, in derselben Reihenfolge.
@Suite struct SettingsTabKeyTests {
    @Test func toolTabsMatchWindowTabs() {
        #expect(SettingsTab.allCases.map(\.key) == SettingsTools.tabs)
        #expect(SettingsTools.tabs.compactMap(SettingsTab.init(key:)) == SettingsTab.allCases)
        #expect(SettingsTab(key: "changes") == .changes)
    }
}
