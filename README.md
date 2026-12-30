# DevMate

Development and Projects tabs for macOS apps, as a Swift package. GitHub and
Azure DevOps sit behind small capability protocols, and the UI shows what each
provider declares.

| Product | Holds |
| --- | --- |
| `DevMateCore` | Models, provider capabilities, the repo registry and lane safety |
| `DevMateGit` | The local Git engine: status, staging, commits, branches, history, diffs, stash and sync |
| `DevMateGitHub` | The GitHub provider, over the `gh` command |
| `DevMateAzure` | The Azure DevOps provider |
| `DevMateUI` | The Development and Projects views |
| `devmate-worktrees` | A command that reports linked worktrees and can remove finished ones |

DevMate has no dependency on any terminal or agent package. An app adapts it to
its own lane store.

## Using it

Pin a revision of `main`:

```swift
.package(url: "https://github.com/focusedsystems/devmate.git", revision: "<commit>")
```

SwiftPM does not resolve two different revisions of one package. If another
package the app uses also pins DevMate by revision, pin the same revision in the
app, and move both pins together.

## Worktrees

`WorktreeRemovalCheck` decides whether a linked worktree can be removed. Its
commit must be in the remote's default branch, or be the head of a pull request
merged into it. Any of these keeps it: a lock, an unfinished merge or rebase,
submodules, uncommitted or hidden changes, ignored files a build cannot
recreate, commits from its detached history that no branch or tag holds, a
process using it, a launchd job, its script or a command link naming it, or use
in the last three days. A checkout on no branch, at a commit in the default
branch, is kept too, as something may run from it. Any check that fails also
keeps the worktree.

No check can see every use, such as another Mac or a program that only names the
folder. The three days without use cover part of that gap.

Each worktree gets one outcome:

- **remove**: proved finished.
- **review**: not proved finished, or a check failed, so a person decides.
- **keep**: in use, recently used, locked, or named by a job or command link.

The command only reports unless given `--remove`. It then removes only the first
group, checking each again first, without force, and keeps its branch. One that
fails that second check goes to review:

```bash
swift run devmate-worktrees ~/path/to/clone
```

The Repos sidebar lists the selected repository's worktrees, with New, Move,
Remove, Open in Terminal and Reveal in Finder. Check All and Clean Up use the
same check. An app adds its own actions with `RepoWorkspaceSlots.worktreeMenu`.

## Projects

`ProjectsView` is the filter row, a sortable table, a board and a detail pane.
It talks only to a `ProjectsProvider`, which says what things are called and
which features exist, so a provider without saved queries shows no Queries view.

```swift
let model = ProjectsModel(
    provider: GitHubProjectsProvider(gh: GitHubCLI(owner: "example")),
    configuration: ProjectsConfiguration(
        containers: ["app", "docs"],
        cache: DiskCache(namespace: "com.example.app"),
        lanePolicy: LanePromptPolicy(owner: "example")
    )
)
model.onOpenLane = { request in /* paste request.prompt into a lane */ }
```

A link or reference to a work item opens in the Projects view, selected in the
list with its detail beside it. The app says how to show that view, through its
own navigation so Back returns to where the person was:

```swift
model.onShowProjects = { appState.selectedTab = .projects }
```

`reveal(url:)`, `reveal(reference:)` and `reveal(_:)` open an item that way;
`openLightbox(_:)` does too once `onShowProjects` is set. Without it, an item
opens in the lightbox, for an app with no Projects view.

The table's columns can be shown or hidden by right-clicking its header, and
the choice is saved per app. Attachments show in the detail pane and the
lightbox, and download through the provider's `authorize(_:)`, so a file kept
behind the host's sign-in still saves.

Dragging a card between columns needs the app to declare the card type in its
`Info.plist`, under `UTExportedTypeDeclarations`: identifier
`systems.focused.devmate.work-card`, conforming to `public.data`.

A provider with relations also gets a Map view, which draws how an item connects
to its parents, its children and what it waits for. `descendants(of:)` and
`dependencies()` are optional: with them a whole branch is read in one request,
and without them it is read an item at a time as it is opened. Comments are
written as formatted text or Markdown, and a provider always receives Markdown.

`swift run ProjectsSnapshot <folder>` draws these views offscreen from made-up
items.

## Development

`DevelopmentView` is Pipelines, Pulls, Commits, Repos and Skills. It lists the
repositories in the registry and shows the segments its provider declares.

```swift
let model = DevelopmentModel(
    provider: GitHubDevelopmentProvider(defaultOwner: "example"),
    source: RegistryRepoSource(bundleID: "com.example.app", fallback: catalog),
    cache: DiskCache(namespace: "com.example.app")
)
model.onOpenCheckout = { repo, request, worktree in /* open a plain shell lane */ }
```

Repos is a full Git client. Anything that changes or discards work asks first,
and nothing force-pushes. Apps add their own menu items and detail views through
`RepoWorkspaceSlots` and `DevelopmentSlots`.

The Repos sidebar's Custom Order is the person's own order once they drag a row
or use Move Up or Move Down, saved per app. Until then it is the app's order, if
it gives one, then by name. An app passes its order as checkout paths, and can
change it later:

```swift
model.repos.preferredOrder = ["~/Developer/app", "~/Developer/docs"]
```

An app can withhold folders by name with `RepoWorkspaceSlots.withheld`. Git is told
to exclude them, so a withheld file is never listed, shown, searched, counted,
stashed or committed from the app. A host's diff that cannot be read with
certainty is held back whole.

Clicking a bar or wedge in the graphs over Pulls, Commits, Pipelines or Skills
shows only that bucket in the list, and clicking it again shows everything. A
token under the graphs names the filter and has a button that clears it. An app
can read or set the filter through `chartFilters`, `toggleChartFilter(_:in:)`
and `clearChartFilter(in:)`.

Skills reads the repositories, the person's own folders and any extra folders
the app gives it. `SkillFoldersSettingsView` lets the person add those folders
in the app's Settings window, keeping the list under a key the app chooses:

```swift
Settings {
    SkillFoldersSettingsView(model: development, store: SkillFolderStore(key: "skillFolders"))
}
```

An app that keeps the list itself passes a binding instead, with
`SkillFoldersSettingsView(model:folders:)`.

### Controls in the view

By default both views put their controls and search field in the window's
toolbar. An app whose toolbar has its own search, or a centred control, can
pass `controls: .pane` to `DevelopmentView` and `ProjectsView`. Everything,
including `slots.toolbar`, then moves to a header in the view, and DevMate adds
nothing to the window's toolbar. `showsNavigation: false` still leaves out the
Development view picker. Command-F puts the cursor in the header's search field
unless a text editor, terminal or other custom view has the keyboard.

## Run view

Opening a run in Pipelines shows its stages, jobs and steps in a sidebar and
the selected one's log beside it, as the host's web page does. The sidebar is a
native outline: stages are headers, jobs disclose their steps, a step that has
not run shows a hollow circle, and the row holding an approval says "waiting".
The log has line numbers, ANSI and `##[section]`, `##[command]`, `##[warning]`
and `##[error]` colouring, groups that collapse, clickable addresses, the
system find bar, and follows a running step. Left and Right collapse and expand,
Command-[ and Command-] go back and forward.

A provider that can show this returns a `RunDetailProvider` from
`runDetail(for:in:)`. `AzureRunDetail` reads a build over the REST API with a
token the app supplies; `AzureCLITokens` is one that asks the person's `az`.
`GitHubRunDetail` reads a workflow run through a transport the app supplies, or
through `gh`. An app can also show the run view on its own, under its own
header:

```swift
let model = RunDetailModel(
    provider: AzureRunDetail(organization: "example", project: "app", buildID: 1, token: { try await signIn.token() }),
    runName: "Build 1"
)
RunDetailView(model: model) { MyRunHeader() }
```

Add `RunDetailCommands()` to the app's commands so every action is in a menu.
A waiting approval shows `RunApprovalCard`; answering it writes to the live
run, so the card asks first.

`swift run RunDetailSnapshot <folder>` draws the view from made-up fixtures
and writes PNGs, without opening a window.

## Checks

The zone check looks for private detail in tracked files, commit messages and
pull request text:

```bash
python3 scripts/zone_check.py
```

## License

MIT, except the parts derived from Apache-2.0 code listed in
`THIRD_PARTY_NOTICES.md`.
