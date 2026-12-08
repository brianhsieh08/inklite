# Ink Lite

A handwriting-first note-taking app for iPad, built with Swift and PencilKit.

## Current Status

**Core functionality**: ✅ Working  
**Shape recognition**: ⚠️ Implemented but not working on physical iPad  
**Product refinement**: 📋 Planned

---

## Features Implemented

### Notebook & Document System
- Home screen with notebook grid
- Create, rename, delete notebooks
- Multi-page notebooks with continuous vertical scrolling
- Automatic page appending
- Ruled, grid, and blank paper templates
- Notebook persistence (UserDefaults + file system)
- Dark/light/system appearance support

### Writing & Editing
- Apple Pencil-only handwriting (finger input ignored)
- Multiple pen colors and thicknesses
- Highlighter with adjustable thickness
- **Stroke eraser**: deletes entire stroke
- **Pixel eraser**: deletes only erased portion
- Rectangular selection + move strokes (including across pages)
- Undo/redo (in-memory, does not survive app restart)

### Images
- Import from Photos or Camera
- HEIC and other format support
- Move, resize, delete images
- Undo/redo for image operations
- Images persist in notebooks
- Pencil writing renders above images

### PDF
- Import multi-page PDFs as notebooks
- Annotate PDF pages
- Export notebooks as multi-page PDFs
- Exports include handwritten ink and inserted images

### Shape Recognition *(Implemented, not working on iPad)*
**Supported shapes**: Lines, Arrows, Circles, Ellipses, Rectangles, Squares, Triangles

**Intended interaction**:
1. Draw a shape with Apple Pencil
2. Hold at the end for ~0.55 seconds
3. See clean shape preview
4. Lift Pencil to finalize

**Current blocker**: Geometry algorithm passes synthetic tests (28 checks passing), but physical iPad drawing does not trigger recognition. Two main possibilities:
1. Pencil touch observation / hold detection mechanism failing
2. Geometry recognition thresholds too strict for natural human drawings

---

## Roadmap

| Priority | Feature | Purpose |
|----------|---------|---------|
| P0 | **Fix shape recognition** | Make existing implementation work reliably |
| P1 | Folders | Organize notebooks into groups |
| P1 | Scribble-to-erase | Scribble over unwanted ink to erase intelligently |
| P1 | Persistent tool preferences | Remember pen, color, thickness, eraser settings |
| P1 | Page management | Insert, duplicate, delete individual pages |
| P2 | Page navigation | Thumbnails and quick jumping between pages |
| P2 | Visual refinement | Improve appearance while retaining minimalism |
| P2 | Custom ink colors | Expand beyond predefined palette |
| P2 | PDF improvements | Page ranges, format choices, better export controls |
| P3 | Notebook covers | More recognizable notebook previews |
| P3 | Integration audit | Comprehensive regression & reliability testing |

### Folder Design (Planned)
- Create folders on home screen
- Move notebooks into folders
- Rename/delete folders
- Tap folder to browse its notebooks
- Notebooks outside folders remain on home screen
- No nested folders initially

### Scribble-to-Erase (Planned)
Different from stroke/pixel erasers: draw a quick scribble over unwanted content → Ink Lite identifies and removes intended strokes automatically.

### Visual Refinement (Planned)
- Minimalist interface
- Strong visual hierarchy
- Clean typography
- Consistent spacing
- Subtle colors and interactions
- Handwriting-first experience
- High-quality native iPad app feel

---

## Technical Debt & Known Risks

| Issue | Impact |
|-------|--------|
| No persistent undo history | Users lose undo history after app restart |
| No page virtualization | Large notebooks may become slow/memory-intensive |
| Synchronous PDF export | Could cause UI responsiveness issues |
| No automated tests | Future changes can silently break features |
| Limited data recovery UI | Persistence failure leaves users without recovery path |
| Small toolbar touch targets | Suboptimal iPad interaction comfort |
| Potential stray `.webp` bundle files | Unnecessary app size |

---

## Architecture Overview

```
InkLiteApp.swift           → App entry point, scene setup
Homeview.swift             → Notebook grid, folder UI (planned)
Notebook.swift             → Notebook model, pages, persistence
NotebookStore.swift        → Notebook CRUD, file management
NotebookView.swift         → Multi-page scroll view, page management
PencilCanvas.swift         → PKCanvasView wrapper, drawing logic
ShapeRecognition.swift     → Geometry recognition algorithm
ShapeDiagnostics.swift     → Synthetic test suite (28 checks)
ToolPreferences.swift      → Tool state (planned persistence)
InkAppearance.swift        → Color/theme management
Folders.swift              → Folder model (planned)
ImageEditingView.swift     → Image manipulation UI
ImageImport.swift          → Photo/Camera import handling
PDFExportView.swift        → PDF export UI
PDFExportOptions.swift     → Export configuration
PageNavigation.swift       → Thumbnail navigation (planned)
PageOrientationTransform.swift → Page transform utilities
CustomInkColorView.swift   → Custom color picker (planned)
NewNotebookSheet.swift     → Create/rename notebook sheet
```

---

## Development Stages

### Stage 1 — Stabilize Shape Recognition (Current Blocker)
- Fix hold detection / touch observation
- Tune geometry thresholds using real Pencil drawings
- Add diagnostics if necessary

### Stage 2 — Complete Handwriting Intelligence
- Shape recognition (working)
- Scribble-to-erase

### Stage 3 — Improve Notebook Organization & Workflow
- Folders
- Persistent tool preferences
- Page management (insert/duplicate/delete)
- Page thumbnails & navigation

### Stage 4 — Polish & Reliability
- Visual refinement
- Custom colors
- PDF improvements
- Performance testing
- Final integration audit

---

## Requirements

- iOS 17.0+ / iPadOS 17.0+
- Xcode 15.0+
- Swift 5.9+
- Apple Pencil (required for handwriting)

---

## Building & Running

```bash
# Open in Xcode
open inkLite.xcodeproj

# Or build from command line
xcodebuild -project inkLite.xcodeproj -scheme inkLite -destination 'platform=iOS Simulator,name=iPad Pro (12.9-inch) (6th generation)' build
```

---

## License

MIT License — see [LICENSE](LICENSE) for details.

---

*Last updated: December 7, 2024*