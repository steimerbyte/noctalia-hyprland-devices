--!nonstrict
barWidget.setGlyph("mouse")
barWidget.setTooltip(noctalia.tr("widget.tooltip"))

function onClick()
  noctalia.togglePanel("simon/hyprland-devices:panel")
end
