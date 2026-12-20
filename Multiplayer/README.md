# NearbySession — reusable source SDK

Include all Swift files in this folder in a separate target; link libsodium with Ristretto255, crypto_box, Ed25519 (see existing Xcode target paths). The folder compiles with Swift Foundation/Clibsodium, without Core/ or SwiftUI. NearbySession.swift exposes a public application-facing interface. App/ contains iOS radio adapter examples and Android/ contains platform bridge/adapter examples. The current iOS/Android game wires its typed NetworkGame directly to RoomNetwork, without the public facade's application payload prefix.

Implement NearbyRadioDriver for each platform, send NearbyRadioEvent to NearbySession.receive on the single session queue. A physical driver transports bytes, advertises metadata and reports transient socket lifecycle. Do not reuse physical connection IDs for independent live sockets.

Flow:
1. App builds NearbySession with player name, role, topology and optional invitation. Add adapters and start; tick every second.
2. UI renders rooms, pending requests, inviteCode, peerIDs and metrics. Host manually approves.
3. Each game distributes one authoritative rosterEntries from host to clients, then lockRoster on every peer. The game must implement its own signed roster code and readiness barrier before starting (see Core/NetworkGame.swift for Phỏm). NearbySession.isReady says required physical connections are available, not agreement of all game peers.
4. send(Data,to:peerID) sends reliable authenticated payload and onMessage receives verified peer ID. In Star a client sends to host; game host relays according to rules. In Mesh send to all required peers. Game-specific signing, validation, ordered state and anti-cheat remain responsibilities of the game. The generic transport is reliable/ordered, not designed for 60Hz unreliable shooter snapshots.
5. Session retains identity and queue across physical path changes while app stays alive. Stop releases radios/keys. No persistence or player migration.

The transport should be reused as source or separately packaged by the integrating developer; no precompiled SDK or binary is shipped.
