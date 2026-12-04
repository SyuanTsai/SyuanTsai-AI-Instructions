# Trust-anchor key tools

These interactive tools generate, convert, and fingerprint the RSA public keys used by the Standard trust-anchor boundary. Run the tool code from a pinned protected-main checkout, and run it only from a user-controlled terminal. Never run it in CI or an agent-controlled terminal.

- `New-TrustAnchorKeyPair.ps1` creates a 3072-bit RSA key, stores only encrypted PKCS#8 (AES-256-CBC, PBKDF2-SHA256, 600000 iterations), and writes canonical public XML.
- `ConvertTo-TrustAnchorPublicKeyXml.ps1` converts a `PUBLIC KEY` PEM to canonical XML.
- `Get-TrustAnchorFingerprint.ps1` reports canonical-XML and SPKI SHA-256 fingerprints for public XML, public PEM, or an encrypted private key.

Passwords are read interactively as `SecureString`; no command accepts a password, password file, or `SecureString` parameter. Both private-key paths and generated public-key output paths must be outside every Git worktree; the pinned tool checkout itself remains the required execution source. Existing targets, symlink/reparse ancestors, hard-linked keys, non-owner keys, Unix group/other permission bits, and unsafe Windows DACLs are rejected.

On Windows, key generation applies a protected DACL to the new private file and assigns ownership to the current user if the token gave the file a different owner. Elevated administrator tokens can default to the Administrators group. The tool assigns the owner through a handle reopened from the retained file object and verifies the owner and DACL before writing the encrypted private key.

The public key files and pinned hashes under `docs/standards/trust-anchors/` are deliberately not changed by these tools. Trust-anchor rotation is a separate approval-boundary change and may merge only after the user verifies its fingerprints with an independent tool.
