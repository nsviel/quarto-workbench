import "../../core/ui" as Shared

Shared.PopupActionButton {
    iconOnly: true
    quiet: true
    implicitHeight: Shared.Config.controlHeight
    required property bool expanded
    glyph: expanded ? "󰊔" : "󰊓"
    tooltip: expanded ? "Collapse" : "Expand"
}
