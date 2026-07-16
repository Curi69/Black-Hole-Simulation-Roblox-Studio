# Black Hole Simulation for Roblox Studio

A CPU-based rotating black hole renderer built for Roblox Studio using Luau, `EditableImage`, and the buffer API.

## Features

* Gravitational lensidng
* Rotating black hole calculations
* Accretion disk rendering
* Relativistic Doppler effects
* Frame dragging
* Photon ring
* Background stars
* Relativistic jets
* Mouse-controlled camera orbit
* Mouse-wheel zoom
* Fast preview rendering while moving
* Higher-quality rendering when the camera stops

## Installation

1. Place `BlackHoleRenderer.luau` in `ReplicatedStorage` as a ModuleScript named `BlackHoleRenderer`.
2. Place `BlackHoleClient.client.luau` in `StarterPlayerScripts` as a LocalScript.
3. Start the game in Roblox Studio.

## Controls

* Drag the mouse to orbit the camera.
* Use the mouse wheel to zoom.
* Press `R` to reset the camera.

## Current Goal

The renderer works, but it is computationally expensive because every pixel performs multiple ray-integration steps on the CPU.

I am looking for help improving performance while preserving:

* Black hole lensing
* Disk rendering
* Frame dragging
* Doppler beaming
* Photon-ring detail
* Camera controls
* Visual accuracy

The main areas that may need improvement are repeated calculations inside the ray loop, adaptive ray stepping, buffer uploads, noise sampling, and progressive rendering.

## Files

* `BlackHoleRenderer.luau` — rendering and simulation logic
* `BlackHoleClient.client.luau` — display, camera controls, and progressive rendering


Project was AI-assisted.
