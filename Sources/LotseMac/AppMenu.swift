import AppKit
import LotseCore

/// Unsichtbares Hauptmenü: Lotse läuft ohne Menüleiste (LSUIElement), AppKit gibt Kürzel aber nur über das Hauptmenü
/// weiter. Ohne „Bearbeiten“ gehen ⌘C/⌘V/⌘A in Textfeldern nicht, ohne „Fenster“ schließt ⌘W kein Fenster.
/// Ziel `nil`: die Befehle laufen über die Responder-Kette an Feld bzw. Fenster vorn.
public enum AppMenu {
    public static func make() -> NSMenu {
        let main = NSMenu(title: L("Hauptmenü"))
        main.addItem(submenu(NSMenu(title: "Lotse"))) // erster Eintrag ist immer das App-Menü

        let edit = NSMenu(title: L("Bearbeiten"))
        edit.addItem(item(L("Widerrufen"), Selector(("undo:")), "z"))
        edit.addItem(item(L("Wiederholen"), Selector(("redo:")), "z", [.command, .shift]))
        edit.addItem(.separator())
        edit.addItem(item(L("Ausschneiden"), #selector(NSText.cut(_:)), "x"))
        edit.addItem(item(L("Kopieren"), #selector(NSText.copy(_:)), "c"))
        edit.addItem(item(L("Einfügen"), #selector(NSText.paste(_:)), "v"))
        edit.addItem(item(L("Alles auswählen"), #selector(NSText.selectAll(_:)), "a"))
        main.addItem(submenu(edit))

        let window = NSMenu(title: L("Fenster"))
        window.addItem(item(L("Schließen"), #selector(NSWindow.performClose(_:)), "w"))
        main.addItem(submenu(window))
        return main
    }

    private static func item(_ title: String, _ action: Selector, _ key: String,
                             _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }

    private static func submenu(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }
}
