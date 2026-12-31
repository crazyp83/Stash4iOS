# Security

Stash4iOS is a client for a self-hosted media and GraphQL library. It does not ship with a server address. You type the address of the server you host.

## App Transport Security

`NSAllowsArbitraryLoads` is enabled. That is intentional.

People run this library on their own machines. The address they enter may be:

- plain HTTP on a home or office LAN
- a `.local` name or a raw IP address
- a custom hostname they chose themselves

iOS App Transport Security exceptions are fixed at build time. The app cannot add a host exception after you type a new server address. A closed ATS policy would block many of those self-hosted setups.

Use HTTPS where you can. Prefer a normal public certificate, or a private certificate together with **Trust this server's certificate** for that saved host and port only.

API keys stay in the Keychain. Passwords are not stored. Debug logs leave out keys, passwords, and cookies.
