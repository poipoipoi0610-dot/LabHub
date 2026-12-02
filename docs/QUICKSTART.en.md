# Get started with LabHub

Use one computer to see your first real device. The **Hub** collects readings, an **agent** reports that computer’s hardware usage, and the Mac app or browser displays the results.

## Get the right download

For macOS 13 or later, the complete kit works on both Apple Silicon and Intel. Download the ZIP and extract it once. [Download the Mac app and launcher](https://github.com/poipoipoi0610-dot/LabHub/releases/latest/download/LabHub-macOS.zip)

| Platform | Choose from the release assets | Open after extraction |
| --- | --- | --- |
| Mac | `LabHub-macOS.zip` | `LabHubBar.app` and `Start LabHub.command`. Keep the executable `labhub` next to the launcher. |
| Windows | The filename ending in `windows_amd64.zip` (Intel/AMD) or `windows_arm64.zip` (ARM) | `labhub.exe` |
| Linux | The filename ending in `linux_amd64.tar.gz` (Intel/AMD) or `linux_arm64.tar.gz` (ARM) | `labhub` |

For example, choose `labhub_0.3.3_windows_amd64.zip` for Windows x64 in v0.3.3. Mac users who only need the command line can choose a `darwin` archive. Public releases can be downloaded without signing in. [All platform downloads](https://github.com/poipoipoi0610-dot/LabHub/releases/latest)

## See your Mac online

1. Drag `LabHubBar.app` into Applications and open it. Later, choose **Help → Getting Started** to reopen the guide. You can change the interface language in **Settings → Language**.
2. In the extracted kit, double-click **Start LabHub.command**. Keep it next to `labhub`. The script starts a private Hub and an agent for this Mac. Keep the Terminal window open and copy the viewer token it displays.
3. In the app’s connection settings, enter `http://127.0.0.1:7331` and the viewer token, then save and connect. Your Mac should appear online in the overview. Readings update every 15 seconds.

Press Control-C in Terminal to stop both processes. Next time, double-click the same script to reuse the configuration in `~/Library/Application Support/LabHub/Quickstart/`. If port 7331 is in use, check whether a Hub is already running there.

**macOS cannot verify the developer?** This Mac release is not notarized. If you trust the copy downloaded from the project’s Releases page, review the blocked app in **System Settings → Privacy & Security**. [Apple’s guide to opening downloaded apps](https://support.apple.com/en-us/102445)

**Already have a Hub?** Open the app and enter the Hub address and viewer token provided by its administrator. Use `127.0.0.1` only when the app and the Hub run on the same computer. An administrator can display the token by running `./labhub token --config hub.json` in the Hub’s configuration directory.

**Just exploring?** From the directory containing the executable, run `./labhub hub --demo --listen 127.0.0.1:3000`. Open `http://127.0.0.1:3000` in your browser, or enter that address in the Mac app with an empty token. Demo devices are labeled. Press Control-C in Terminal to finish.

## See a Windows or Linux computer online

Open two terminals in the extracted folder containing the executable. On Windows, use PowerShell and replace `./labhub` with `.\labhub.exe` in the commands below.

**First terminal.** Initialize a Hub, pair this computer, and start the Hub. Initialization and pairing are only needed once.

```sh
./labhub init --config hub.json
./labhub pair --config hub.json --id my-pc --name "My PC" --url http://127.0.0.1:7331 --out my-pc.agent.json
./labhub hub --config hub.json
```

**Second terminal.** Copy the token printed by the first command and keep the agent running.

```sh
./labhub token --config hub.json
./labhub agent --config my-pc.agent.json
```

On that computer, open `http://127.0.0.1:7331` in a browser and sign in with the viewer token. Look for **My PC** marked online. Keep both terminals open while monitoring. Press Control-C in each terminal to stop.

## Add a second device with Tailscale

Sign the Hub and the second computer in to the same Tailscale network. On the second computer, run `./labhub collector` (Windows: `.\labhub.exe collector`). On the Hub computer, open **Tailscale Devices** in the Mac app or local web console, select the computer, and save. The collector listens on the device’s Tailscale address on TCP 7332. If collection is unreachable, check that the collector is running and the tailnet allows the Hub to reach that port. [Full project guide](../README.md)

## Build from source or try a development build

For a source build, choose **Code → Download ZIP** on the repository page and extract the source. Install Apple's Command Line Tools (`xcode-select --install`) and Go 1.24 or later. In Terminal, type `cd` followed by a space, drag the folder containing `go.mod` into Terminal, and press Return. Run `bash macos/package.sh`. Open the resulting `dist/LabHub-macOS.zip` for the complete kit. To build just the app for an existing Hub, run `bash macos/build.sh` with Apple's tools. On Windows or Linux you can build the CLI from source with `go build -o labhub.exe ./cmd/labhub` or `go build -o labhub ./cmd/labhub`, respectively. [Download Go](https://go.dev/dl/)

For development builds, sign in to GitHub and open the **Artifacts** section of a workflow run. Download `LabHub-macOS-unnotarized` for the Mac kit or `labhub-cross-platform-unsigned` for the platform archives. [LabHub Actions](https://github.com/poipoipoi0610-dot/LabHub/actions/workflows/build.yml)
