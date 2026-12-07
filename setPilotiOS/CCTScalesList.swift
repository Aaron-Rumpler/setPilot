import SwiftUI

/// The chosen bulb's custom CCT scales, each opening its editor.
struct CCTScalesList: View {
    let model: Model
    @Environment(\.openRoute) private var openRoute
    @State private var deleting: CCTScale?
    /// The name in the delete confirmation, kept while it closes (deleting is cleared first).
    @State private var deletingName = ""

    var body: some View {
        let scales = model.library.scales(for: model.chosenMAC)
        // Not while the stored scales are a newer build's: nothing here would
        // reach them, or iCloud.
        let locked = !model.library.canEdit(Library.cctScalesKey)
        List {
            // Stored by a newer build this one can't read (some taken from iCloud meanwhile are
            // listed): why they can't be added to or changed. Empty, the overlay says it.
            if !scales.isEmpty, let note = model.library.newerNote(forScalesOf: model.chosenMAC) {
                Text(note).font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(scales) { scale in
                NavigationLink(value: HandoffRoute.cctScale(scale.id)) {
                    CCTScaleRow(scale: scale, inUse: model.scaleForTemperature == scale.id)
                }
                .contextMenu {
                    Button {
                        model.assignTemperatureScale(scale.id)
                    } label: { Label("Use for Temperature", systemImage: "checkmark") }
                        .disabled(scale.range == nil)
                    Button {
                        _ = model.duplicateScale(scale)
                    } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
                        .disabled(locked)
                    Button(role: .destructive) {
                        deleting = scale
                    } label: { Label("Delete", systemImage: "trash") }
                        .disabled(locked)
                }
            }
            .onDelete(perform: locked ? nil : { offsets in
                if let i = offsets.first { deleting = scales[i] }
            })
        }
        .overlay {
            if scales.isEmpty {
                ContentUnavailableView {
                    Label("No Scales", systemImage: "thermometer.medium")
                } description: {
                    Text(model.library.newerNote(forScalesOf: model.chosenMAC)
                         ?? (model.chosenMAC == nil
                         ? "Connect to a bulb first: scales are kept per bulb."
                         : "A scale turns kelvin into RGBCW, for Temperature's CCT Scale choice. Start from the bulb's own table and change it, or extend it below 2200 K."))
                } actions: {
                    Button("New Scale") {
                        if let id = model.newScale()?.id { openRoute(.cctScale(id)) }
                    }
                        .disabled(model.chosenMAC == nil
                                  || !model.library.canEdit(Library.cctScalesKey))
                }
            }
        }
        .navigationTitle("CCT Scales")
        .handoff(.cctScales)
        // (Its editor, a new scale's too, is RootView's destination for the route.)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    if let id = model.newScale()?.id { openRoute(.cctScale(id)) }
                } label: { Label("New Scale", systemImage: "plus") }
                    .disabled(model.chosenMAC == nil
                              || !model.library.canEdit(Library.cctScalesKey))
            }
        }
        .onChange(of: deleting?.name) { _, name in if let name { deletingName = name } }
        .confirmationDialog("Delete “\(deleting?.name ?? deletingName)”?",
                            isPresented: Binding(get: { deleting != nil },
                                                 set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible,
                            presenting: deleting) { d in
            Button("Delete", role: .destructive) {
                if let mac = model.chosenMAC, model.library.canEdit(Library.cctScalesKey) {
                    model.library.removeScale(d.id, for: mac)
                }
                deleting = nil
            }
        } message: { _ in
            Text("Presets that use it will stop working.")
        }
    }
}
