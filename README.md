# Flowrr

A native, offline, keyboard-first diagram editor for macOS 14 and later.

## Features

- Draw flowcharts on a visual canvas using shapes, connectors, labels, and groups.
- Edit diagrams directly on the canvas or in a synchronized text-based editor.
- Arrange and align nodes, use keyboard shortcuts, and access actions through a command palette.
- Copy selections as images or diagram code, and export PDF, PNG, SVG, or Markdown.
- Save portable local diagram documents and use command-line tooling for document operations.
- Optional MCP integration for local diagram automation.

## Build and test

Install Xcode and XcodeGen, then run:

```sh
make project
FLOWRR_SKIP_INSTALL=1 make build
make test
```

The example document is at `samples/hello.flowdoc`. The file format schema is in `schema/`.

## License

GNU General Public License v3.0 only. See [LICENSE](LICENSE).
