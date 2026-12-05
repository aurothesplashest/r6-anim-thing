# R6 GitHub Animation Library (executor edition)

This edition is for a client-side executor workflow. It does not use a Roblox server script, RemoteFunction, or `HttpService:GetAsync`. The executor bootstrap uses `loadstring(game:HttpGet(...))()` to download the Lua loader, and the loader uses `game:HttpGet()` to download JSON animation files from a public GitHub repository.

The player applies poses to the local R6 character's `Motor6D.Transform`. This is client-side visual playback; it is not guaranteed to replicate to other players. The loader automatically opens a draggable dark-purple control panel after it starts.

## Repository layout

Upload the contents of this folder to the root of a **public** GitHub repository:

```text
YourRepository/
├── R6AnimationLoader.lua
├── manifest.json
└── animations/
    ├── dance.json
    ├── idle.json
    ├── walk.json
    └── wave.json
```

Only add animation names to `manifest.json` after their matching JSON files exist. The included manifest is an example list; the animation JSON files must be exported from your own `KeyframeSequence` objects.

## 1. Configure the loader

Open `R6AnimationLoader.lua` and change:

```lua
local GITHUB_USER = "YOUR_GITHUB_USERNAME"
local GITHUB_REPO = "YOUR_REPOSITORY"
local GITHUB_BRANCH = "main"
```

Use the GitHub account name, repository name, and branch that contain the files. The repository must be public for raw GitHub URLs to work without authentication.

## 2. Export animations

Use `R6KeyframeExporter.plugin.lua` from the companion exporter package:

1. In Roblox Studio, create a normal Script and paste the plugin source into it.
2. Right-click that Script in Explorer and choose **Save as Local Plugin**.
3. Select exactly one R6 `KeyframeSequence` in Explorer.
4. Open the **R6 Animation Library** toolbar tool and click **Export selected sequence**.
5. Click the JSON output box, press Ctrl+A, then Ctrl+C.
6. Save the copied text as `animations/<sequence-name>.json` in your GitHub repository.
7. Add the filename without `.json` to the `animations` array in `manifest.json`.

Use filenames containing only letters, numbers, underscores, and hyphens. For example, rename an animation to `walk_cycle` before exporting if its original name has spaces.

The exporter writes the pose hierarchy, all 12 CFrame components, easing style/direction, pose weight, keyframe names/times, marker names/values, loop setting, priority, and sequence length.

## 3. Run it from your executor

Replace `USERNAME` and `REPOSITORY` in this command. The UI opens automatically:

```lua
local R6 = loadstring(game:HttpGet("https://raw.githubusercontent.com/USERNAME/REPOSITORY/main/R6AnimationLoader.lua"))()
```

Single-line version:

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/USERNAME/REPOSITORY/main/R6AnimationLoader.lua"))()
```

Replace `USERNAME` and `REPOSITORY` with your own public GitHub details. Or paste the included `ExecutorCommand.lua` after editing its repository URL.

The loader also saves its API as `R6AnimationLibrary` in the executor environment when `getgenv()` is available.

## Control panel

The control panel is created automatically when the loader runs.

- Each animation appears as a toggle-style card. Clicking a card starts that animation; clicking it again stops it. Selecting another card switches to that animation.
- **Refresh** reloads `manifest.json` from GitHub.
- **Stop Playback** stops the active track and restores the captured joint transforms.
- **Speed − / +** adjusts playback speed from `0.25x` to `3.00x`.
- **Loop: AUTO / ON / OFF** cycles between the exported loop setting, forced looping, and no looping. Changing this setting restarts the current animation so the new setting applies.
- **Minimize** hides the panel and leaves a small `R6` restore tab.
- **Destroy (×)** closes the panel, disconnects its UI connections, and stops playback.
- Re-executing the loader removes the previous panel before creating a fresh one.

The panel can be dragged by its top bar. The animation list is read from the `animations` array in `manifest.json`.

## Playback API

```lua
R6.Play("dance")             -- play animations/dance.json
R6.Play("walk", 1.25)        -- play at 1.25x speed
R6.Play("idle", 0.8, true)   -- force looping
R6.SetSpeed(0.75)            -- change current speed
R6.SetLooped(false)          -- stop looping current animation
R6.Stop()                    -- restore the joint transforms captured at start
R6.List()                    -- fetch manifest.json and return its animations array
R6.GetCurrent()              -- return current animation name
```

`Play()` returns `(true, animationName)` on success or `(false, errorMessage)` on failure.

## Technical notes

- **R6 only.** The current character must have `Humanoid.RigType == R6`.
- **Local playback.** The player writes `Motor6D.Transform` on the local client. This is not a supported way to replicate animation to other players.
- **R6 hierarchy.** The exporter expects the usual hierarchy: `HumanoidRootPart > Torso > Head/Left Arm/Right Arm/Left Leg/Right Leg`. It maps each parent-child pose pair to the corresponding Motor6D.
- **Easing.** The player uses TweenService easing curves. `CubicV2` is mapped to `Cubic`, so tiny timing differences from Roblox's internal animation evaluator are possible.
- **Priority blending.** The priority value is preserved in JSON as metadata, but this custom player does not blend multiple animation tracks by Roblox animation priority.
- **Root movement.** The player animates the root joint pose (`HumanoidRootPart|Torso`) but does not reposition the character's actual root part through the world.
- **Executor support.** The code assumes the executor provides `loadstring` and `game:HttpGet`, as in the command in this README. It uses `gethui()` or `get_hidden_gui()` when available, and falls back to `CoreGui` / `PlayerGui` for the interface. Executor APIs differ, so compatibility can vary.
