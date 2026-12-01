import SwiftUI
import PhotosUI
import PencilKit
@preconcurrency import UIKit
@preconcurrency import PDFKit
import UniformTypeIdentifiers
import ImageIO
@preconcurrency import AVFoundation
import FoundationModels
import Speech
import AuthenticationServices
@preconcurrency import Vision

struct NotebookCanvasSurface: View {
    @EnvironmentObject var store: NoviStore

    let notebookID: UUID
    let book: NoviNotebook
    let page: NoviPage
    let currentPageID: UUID?
    @Binding var pagerSelection: UUID?
    let newPageSentinel: UUID
    @ObservedObject var inkController: NoviInkController
    let onSmartVisualAction: (NoviSmartVisualRequest) -> Void
    let onPasteContent: (NoviPage, CGPoint?) -> Void
    let onDropImageData: (NoviPage, Data) -> Void
    let onImageEditRequested: (UUID, UUID, Bool) -> Void

    var body: some View {
        Group {
            if book.effectiveKind == .whiteboard {
                NoviInfiniteWhiteboardCanvas(
                    template: page.template,
                    drawingData: page.drawingData,
                    noviInkData: page.noviInkData ?? Data(),
                    visuals: page.whiteboardVisuals ?? [],
                    zoomScale: page.whiteboardZoomScale,
                    offsetX: page.whiteboardOffsetX,
                    offsetY: page.whiteboardOffsetY,
                    inkController: inkController,
                    onDrawingChanged: { data in
                        store.updateDrawing(
                            bookID: notebookID,
                            pageID: page.id,
                            data: data
                        )
                    },
                    onNoviInkChanged: { data in
                        store.updateNoviInk(bookID: notebookID, pageID: page.id, data: data)
                    },
                    onVisualsChanged: { visuals in
                        store.updateWhiteboardVisuals(
                            bookID: notebookID,
                            pageID: page.id,
                            visuals: visuals
                        )
                    },
                    onViewportChanged: { zoom, x, y in
                        store.updateWhiteboardViewport(
                            bookID: notebookID,
                            pageID: page.id,
                            zoomScale: zoom,
                            offsetX: x,
                            offsetY: y
                        )
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
            } else {
                notebookPager
            }
        }
    }

    private var notebookPager: some View {
        NoviDeliberatePagePager(
            pageIDs: book.pages.map(\.id),
            selection: $pagerSelection,
            newPageID: newPageSentinel,
            pageSize: book.canvasSize
        ) { id in
            if let notebookPage = book.pages.first(where: { $0.id == id }) {
                AnyView(notebookCanvas(for: notebookPage))
            } else {
                AnyView(NoviNewPagePreview(
                    template: book.pages.last?.template ?? page.template,
                    pageSize: book.canvasSize
                ).allowsHitTesting(false))
            }
        }
        .ignoresSafeArea()
    }

    private func notebookCanvas(for notebookPage: NoviPage) -> some View {
                NoviWritingCanvas(
                    template: notebookPage.template,
                    pageSize: notebookPage.effectiveCanvasSize(fallback: book.canvasSize),
                    isWhiteboard: false,
                    drawingData: notebookPage.drawingData,
                    noviInkData: notebookPage.noviInkData ?? Data(),
                    aiNote: notebookPage.aiNote,
                    aiNoteImageData: notebookPage.aiNoteImageData,
                    importedPDFData: notebookPage.importedPDFData,
                    importedPageCrop: notebookPage.importedPageCrop,
                    pageVisuals: notebookPage.pageVisuals ?? [],
                    isActive: currentPageID == notebookPage.id,
                    inkController: inkController,
                    onDrawingChanged: { data in
                        store.updateDrawing(
                            bookID: notebookID,
                            pageID: notebookPage.id,
                            data: data
                        )
                    },
                    onNoviInkChanged: { data in
                        store.updateNoviInk(bookID: notebookID, pageID: notebookPage.id, data: data)
                    },
                    onPageVisualsChanged: { visuals in
                        store.updatePageVisuals(
                            bookID: notebookID,
                            pageID: notebookPage.id,
                            visuals: visuals
                        )
                    },
                    onImageEditRequested: { visualID in
                        onImageEditRequested(notebookPage.id, visualID, false)
                    },
                    onSmartVisualAction: onSmartVisualAction,
                    onPasteRequested: { logicalPoint in
                        onPasteContent(notebookPage, logicalPoint)
                    },
                    onSwipeNext: {},
                    onSwipePrevious: {}
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
                .task(id: notebookPage.id) {
                    await store.refreshImportedPageLayout(bookID: notebookID, pageID: notebookPage.id)
                }
                .onDrop(of: [UTType.image.identifier], isTargeted: nil) { providers in
                    guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }) else {
                        return false
                    }
                    provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                        guard let data,
                              let image = UIImage(data: data),
                              let png = image.pngData() else { return }
                        DispatchQueue.main.async {
                            onDropImageData(notebookPage, png)
                        }
                    }
                    return true
                }
    }

}
