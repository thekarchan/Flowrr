import AppKit
import FlowrrKit
import SwiftUI

@MainActor
@Observable
final class CodeWorkspace {
    var text = ""
    var parsed: MermaidSource?
    var diagnostic: MermaidDiagnostic?
    var parsing = false
    var conflicted = false
    var projectionError: String?
    var highlighted: [NSRange] = []
    var reveal: NSRange?
    var selection: Set<String> = []
    var draftBase: String?
    @ObservationIgnored weak var editor: MermaidTextView?
    @ObservationIgnored private var request: Task<Void, Never>?
    @ObservationIgnored private var code: MermaidCode?
    @ObservationIgnored private var documentID: UUID?
    @ObservationIgnored private var nativeGraph = Graph()
    @ObservationIgnored private var draftOriginal: FlowDocument?
    @ObservationIgnored private var pastInputs: [String] = []
    @ObservationIgnored private var futureInputs: [String] = []
    @ObservationIgnored private var locations: [(String, NSRange)] = []
    @ObservationIgnored private var committed: MermaidSource?
    @ObservationIgnored private var prepared: (text: String, source: MermaidSource)?

    deinit { request?.cancel() }

    var hasPreparation: Bool { prepared != nil }

    func parsedSource(for document: FlowDocument) -> MermaidSource? {
        if code?.text == MermaidCode(document: document).text { return committed }
        return nil
    }

    func prepare(_ source: MermaidSource, text: String) {
        prepared = (text, source)
    }

    func update(_ document: FlowDocument, selection ids: Set<String>, reveal shouldReveal: Bool = false) {
        let next = MermaidCode(document: document)
        let switching = documentID != document.id
        if switching {
            request?.cancel()
            documentID = document.id
            code = nil
            committed = nil
            prepared = nil
            diagnostic = nil
            projectionError = nil
            draftBase = nil
            draftOriginal = nil
            pastInputs = []
            futureInputs = []
            if let stored = UserDefaults.standard.dictionary(forKey: draftKey),
               let saved = stored["text"] as? String, let base = stored["base"] as? String {
                text = saved
                draftBase = base
                if base == next.text { draftOriginal = document }
            }
        }
        nativeGraph = document.graph
        selection = ids
        if next != code || switching {
            request?.cancel()
            parsing = false
            code = next
            if let prepared, prepared.text == next.text { committed = prepared.source }
            else { committed = try? MermaidSource.parse(next.text) }
            prepared = nil
            if draftBase == nil || text == next.text {
                text = next.text
                draftBase = nil
                diagnostic = nil
                conflicted = false
                parsed = committed
                if let parsed { locations = next.references(in: parsed, document: document) }
                else { locations = [] }
                persist()
            } else {
                conflicted = draftBase != next.text
                locations = []
            }
        }
        if draftBase == nil {
            highlighted = locations.filter { ids.contains($0.0) }.map(\.1)
            if shouldReveal { reveal = highlighted.first }
        } else {
            highlighted = []
        }
    }

    func change(_ value: String, document: @escaping () -> FlowDocument,
                commit: @escaping (MermaidEdit) -> Void, recordInput: Bool = true) {
        guard let code else { return }
        request?.cancel()
        if recordInput, value != text {
            pastInputs.append(text)
            if pastInputs.count > 64 { pastInputs.removeFirst() }
            futureInputs.removeAll()
        }
        text = value
        if draftBase == nil {
            draftBase = code.text
            draftOriginal = document()
        }
        highlighted = []
        diagnostic = nil
        projectionError = nil
        conflicted = draftBase != code.text && draftOriginal == nil
        if value == code.text {
            draftBase = nil
            conflicted = false
            parsing = false
            persist()
            return
        }
        persist()
        parsing = true
        request = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(110))
                guard let self, self.text == value, self.editor?.hasMarkedText() != true else { return }
                let before = document()
                let baseline = self.draftOriginal
                let expectedSource = self.draftBase
                let baseCode = self.code
                let prior = self.committed
                let work = Task.detached(priority: .userInitiated) {
                    let currentText = MermaidCode(document: before).text
                    let beforeParse = baseCode?.text == currentText ? prior : nil
                    let parsed = try beforeParse?.revising(currentText, to: value) ?? MermaidSource.parse(value)
                    let after: FlowDocument
                    if currentText == expectedSource {
                        after = try MermaidCode.applying(value, parsed: parsed, to: before, previous: beforeParse)
                    } else if let baseline {
                        after = try MermaidCode.rebasing(value, parsed: parsed, from: baseline, onto: before)
                    } else {
                        throw AutomationError("edit_conflict", L("The canvas changed since this draft was saved."))
                    }
                    let saved = MermaidCode(document: after).text
                    return (saved, saved == value ? parsed : try MermaidSource.parse(saved), after)
                }
                let (saved, parsed, after) = try await withTaskCancellationHandler {
                    try await work.value
                } onCancel: {
                    work.cancel()
                }
                try Task.checkCancellation()
                guard self.text == value, self.editor?.hasMarkedText() != true else { return }
                if document() != before {
                    self.change(value, document: document, commit: commit, recordInput: false)
                    return
                }
                self.prepared = (saved, parsed)
                self.parsing = false
                self.conflicted = false
                self.draftBase = nil
                self.draftOriginal = nil
                self.pastInputs.removeAll()
                self.futureInputs.removeAll()
                self.persist()
                commit(MermaidEdit(name: "Edit Mermaid", before: before, after: after))
            } catch is CancellationError {
                return
            } catch let issue as MermaidDiagnostic {
                guard !Task.isCancelled, let self, self.text == value else { return }
                self.parsing = false
                self.diagnostic = issue
            } catch {
                guard !Task.isCancelled, let self, self.text == value else { return }
                self.parsing = false
                self.conflicted = (error as? AutomationError)?.code == "edit_conflict"
                self.projectionError = error.localizedDescription
            }
        }
    }

    func historyText(redo: Bool) -> String? {
        if redo {
            guard let next = futureInputs.popLast() else { return nil }
            pastInputs.append(text)
            return next
        }
        guard draftBase != nil, let previous = pastInputs.popLast() else { return nil }
        futureInputs.append(text)
        return previous
    }

    func protectSource(_ source: String, document: FlowDocument) {
        if documentID != document.id { update(document, selection: selection) }
        guard draftBase == nil else { return }
        text = source
        draftBase = source
        draftOriginal = document
        persist()
    }

    func pauseForComposition() {
        request?.cancel()
        parsing = false
    }

    func discardDraft(document: FlowDocument) {
        request?.cancel()
        draftBase = nil
        draftOriginal = nil
        pastInputs = []
        futureInputs = []
        code = nil
        update(document, selection: selection)
        persist()
    }

    func exportDraft() {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
    }

    func ids(at range: NSRange) -> Set<String> {
        guard draftBase == nil else { return [] }
        let matches = locations.filter { _, target in
            range.length == 0
                ? NSLocationInRange(range.location, target) || NSMaxRange(target) == range.location
                : NSIntersectionRange(range, target).length > 0
        }
        return Set(matches.map(\.0))
    }

    func completions(at offset: Int, explicit: Bool) -> MermaidEditorTools.CompletionList {
        MermaidEditorTools.completions(text, at: offset, nodes: nativeGraph.nodes, explicit: explicit)
    }

    private var draftKey: String { "flowrr.mermaid.draft.\(documentID?.uuidString ?? "")" }

    private func persist() {
        guard documentID != nil else { return }
        if let base = draftBase {
            UserDefaults.standard.set(["text": text, "base": base], forKey: draftKey)
        } else {
            UserDefaults.standard.removeObject(forKey: draftKey)
        }
    }
}
