import SwiftUI

struct DeviceManagementView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var editingID: String?
    @State private var name = ""
    @State private var folderName = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Devices").font(.title2.weight(.semibold))
            Text("Choose a folder name for each device, including lowercase names. Changes apply to future imports; existing folders are not renamed or moved.")
                .font(.callout)
                .foregroundStyle(.secondary)

            List(appState.settings.availableDevices) { device in
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(device.name)
                        Text(device.folderName + "/")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Edit") {
                        editingID = device.id
                        name = device.name
                        folderName = device.customFolderName ?? ""
                        error = nil
                    }
                    Button("Remove") {
                        appState.settings.removeDevice(device.id)
                        appState.saveSettings()
                        if editingID == device.id { clearEditor() }
                    }
                    .disabled(appState.settings.availableDevices.count == 1)
                    .help("Removes the device from this list. Media files are kept. Keep at least one device.")
                }
                .padding(.vertical, 4)
            }
            .frame(height: 220)

            Text(editingID == nil ? "Add device" : "Edit device")
                .font(.headline)
            VStack(alignment: .leading, spacing: 6) {
                Text("Device name").font(.caption).foregroundStyle(.secondary)
                TextField("Device name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { saveDevice() }
                Text("Target folder name").font(.caption).foregroundStyle(.secondary)
                TextField("Automatic: " + ImportDevice.folderName(for: name), text: $folderName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { saveDevice() }
                Text("Leave blank to use the device name without spaces.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(editingID == nil ? "Add" : "Save") { saveDevice() }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if editingID != nil {
                    Button("Cancel") { clearEditor() }
                }
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Text("Removing a device keeps its media. Keep at least one device.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 540)
    }

    private func saveDevice() {
        if let editingID {
            error = appState.settings.renameDevice(editingID, to: name, folderName: folderName)
        } else {
            error = appState.settings.addDevice(named: name, folderName: folderName)
        }
        if error == nil {
            appState.saveSettings()
            clearEditor()
        }
    }

    private func clearEditor() {
        editingID = nil
        name = ""
        folderName = ""
        error = nil
    }
}
