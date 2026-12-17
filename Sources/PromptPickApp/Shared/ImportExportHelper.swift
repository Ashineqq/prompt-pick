import AppKit
import Foundation
import PromptPickCore
import UniformTypeIdentifiers

/// 主窗口与设置页共用的整库导入/导出（NSPanel + NSAlert）。
@MainActor
enum ImportExportHelper {

    static func exportLibrary(model: AppModel) {
        let panel = NSSavePanel()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        panel.nameFieldStringValue = "PromptPick-备份-\(formatter.string(from: Date())).json"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try model.exportData()
            try data.write(to: url, options: .atomic)
            showAlert(
                title: "导出完成",
                message: "已导出 \(model.prompts.count) 条 Prompt 和 \(model.categories.count) 个分类。"
            )
        } catch {
            showAlert(title: "导出失败", message: error.localizedDescription)
        }
    }

    static func importLibrary(model: AppModel) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "导入"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            showAlert(title: "导入失败", message: "读不到这个文件：\(error.localizedDescription)")
            return
        }

        let modeAlert = NSAlert()
        modeAlert.alertStyle = .informational
        modeAlert.messageText = "导入方式"
        modeAlert.informativeText = "合并会保留现有内容，冲突的条目保留本机版本；覆盖会清空现有库。"
        modeAlert.addButton(withTitle: "合并到现有库")
        modeAlert.addButton(withTitle: "覆盖现有库")
        modeAlert.addButton(withTitle: "取消")
        let modeResponse = modeAlert.runModal()
        let mode: ImportMode
        switch modeResponse {
        case .alertFirstButtonReturn:
            mode = .merge
        case .alertSecondButtonReturn:
            mode = .overwrite
        default:
            return
        }

        if mode == .overwrite {
            let confirm = NSAlert()
            confirm.alertStyle = .warning
            confirm.messageText = "覆盖现有库？"
            confirm.informativeText = "将清空当前 \(model.prompts.count) 条 Prompt 和 \(model.categories.count) 个分类，此操作不可撤销。"
            confirm.addButton(withTitle: "覆盖导入")
            confirm.addButton(withTitle: "取消")
            guard confirm.runModal() == .alertFirstButtonReturn else { return }
        }

        do {
            let report = try model.importData(data, mode: mode)
            var message = report.message.isEmpty
                ? "导入完成：新增 \(report.imported) 条，跳过 \(report.skipped) 条。"
                : report.message
            if !report.conflicts.isEmpty {
                message += "\n\n冲突（已保留本机版本）：\n"
                    + report.conflicts.map { "[冲突] \($0)" }.joined(separator: "\n")
            }
            showAlert(title: "导入完成", message: message)
        } catch {
            showAlert(title: "导入失败", message: "没有改动现有库。\(error.localizedDescription)")
        }
    }

    static func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        alert.runModal()
    }
}
