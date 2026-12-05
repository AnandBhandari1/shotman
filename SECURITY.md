# Security & Privacy

## Privacy guarantees

- **Zero network access:** Shotman contains no networking code, analytics, crash reporters, or third-party dependencies. It links only Apple system frameworks.
- **Local-only storage:** Screenshots and recordings are saved directly to `~/Pictures/Shotman` (or the `--out` path you pass to the CLI) with owner-only (`0600`) file permissions.
- **Permissions:**
  - **Screen & System Audio Recording:** Required by macOS to capture screenshots, screen recordings, and optional system audio.
  - **Microphone:** Only requested when you explicitly enable **Record Microphone** (or pass `--mic`).
- **Redaction:** Use the **Redact** tool (solid black fill) in the editor for sensitive information such as passwords or API keys. The **Blur** tool is for visual softening only.

## Verifying downloads

Each release includes the SHA-256 checksum of the DMG in the release notes. Verify your download before opening:

```bash
shasum -a 256 Shotman-<version>.dmg
```

Shotman is currently ad-hoc signed (not notarized by Apple). If you prefer not to bypass Gatekeeper on a downloaded DMG, you can audit the code and build it locally from source with `scripts/build-app.sh --install`.

## Reporting a vulnerability

If you find a security issue, please open a private security advisory on GitHub (<https://github.com/AnandBhandari1/shotman/security/advisories/new>) or contact the repository owner before disclosing it publicly.
