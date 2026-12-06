# Flowrr

A native, offline, keyboard-first diagram editor for macOS 14 and later.

- Visual canvas and text-based editing
- Local diagram documents, editing, import and export
- Keyboard shortcuts and a command palette
- Command-line document tooling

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
