# Tasku

タスクリスト — a beautiful terminal task manager.

Colour-coded priorities, status tracking, project colours, SQLite persistence, and a clean CLI interface. Pair it with [Tasku Cloud](https://tasku.cloud) for backup, sync, and team collaboration.

![Tasku List](screenshots/tasku-list.png)

## Requirements

Ruby **>= 3.1.0**. Check your version:

```bash
ruby --version
```

If you need to install or upgrade Ruby, use [rbenv](https://github.com/rbenv/rbenv) or [asdf](https://asdf-vm.com):

```bash
# with rbenv
rbenv install 3.4.0
rbenv global 3.4.0

# with asdf
asdf install ruby 3.4.0
asdf global ruby 3.4.0
```

## Installation

```bash
gem install tasku
```

### Sync to Tasku Cloud (optional, free)

Back up your tasks and sync them across machines with [Tasku Cloud](https://tasku.cloud/?utm_source=github&utm_medium=readme). It's free for individuals.

```bash
gem install tasku
# sign up free at https://tasku.cloud/users/sign_up
# then create an API token under Settings → API Tokens
tasku cloud login <token>
tasku cloud sync
```

Sync runs when you call `tasku cloud sync`. Alias it or add it to cron to sync without thinking about it. Check your connection anytime with `tasku cloud status`.

## Usage

Run `tasku` with no arguments to see the full command list:

```bash
tasku
```

```
tasku add              Create a new task
tasku list             List all tasks
tasku show ID          Show task details
tasku edit ID          Edit a task
tasku done ID          Mark a task as done
tasku delete ID        Delete a task
tasku stats            Show task statistics
tasku projects         List all projects
tasku categories       List all categories
tasku colour           Set a project colour
tasku config           Manage user preferences
tasku git              Manage git repo links for auto branch checkout
tasku note             Markdown notes (add, list, show, edit, delete)
tasku cloud            Sync tasks with Tasku Cloud (login, sync, status, logout)
tasku version          Show version
```

---

### Adding a task

```bash
tasku add --name "Write docs" --priority high --due 2026-07-15
```

Or use interactive mode:

```bash
tasku add -i
```

### Listing tasks

```bash
tasku list                          # all tasks
tasku list --status todo            # filter by status
tasku list --priority high          # filter by priority
tasku list --project "MyApp"        # filter by project
tasku list --overdue                # overdue tasks only
tasku list --sort due --order desc  # sorted
```

Each row displays a **colour bar** made up of three segments — project, priority, and status — giving you an instant visual read on every task.

### Editing a task

```bash
tasku edit 1 --name "New name" --priority urgent
tasku edit 1 --clear tags,hours
```

### Valid values

| Field    | Values                                                            |
|----------|-------------------------------------------------------------------|
| Priority | `none`, `low`, `medium`, `high`, `urgent`                         |
| Status   | `backlog`, `todo`, `in_progress`, `done`, `cancelled`, `archived` |

---

### Git auto branch checkout

Link a project code to a git repo and Tasku will automatically create and checkout a branch whenever you move a task to `in_progress`.

```bash
tasku git link MDO ~/Sites/mado       # link project code to a repo
tasku git unlink MDO                  # remove a link
tasku git list                        # show all links
```

Once linked, setting a task to `in_progress` via the CLI will checkout a branch named `CODE-ID-name-slug`:

```bash
tasku edit 42 --status in_progress
# ✓ Task #42 updated — Build login page
# git: created and switched to branch MDO-42-build-login-page
```

If the branch already exists (e.g. you set a task back to `in_progress` after pausing it), Tasku switches to it instead of creating a new one.

Branch links are saved to `~/.tasku/config.json` and only apply to the CLI — the interactive Mado panel is not affected.

---

### Project colours

Assign a hex colour to any project. The colour appears in the row bar, the project name column, and the stats view.

```bash
tasku colour "MyApp" "#4A90D9"   # set a colour
tasku colour "MyApp"             # clear the colour
```

![Tasku Projects](screenshots/tasku-projects.png)

Each project also has a 3-letter code (`MDO`, `TAS`…), taken from its tasks. `tasku projects` shows it. Tasks in a project share its code: a new task picks it up automatically, and a different code is rejected.

---

### Notes

Write markdown notes in your editor and keep them next to your tasks. A note belongs to a project (by its code) and can be linked to a task.

```bash
tasku note add "Release checklist" -p MDO      # opens $EDITOR
tasku note add "Idea" -p MDO -b "Short body"   # body inline
cat draft.md | tasku note add "Draft" -p MDO   # body piped in
tasku note add "Login notes" -t MDO-42         # link to a task (takes its project)

tasku note list                    # pinned first, then most recent
tasku note list -p MDO             # by project (code or name)
tasku note list -t 42 --tag docs   # by task or tag
tasku note show 3                  # rendered markdown
tasku note show 3 --raw            # raw markdown, for piping
tasku note edit 3                  # opens $EDITOR
tasku note delete 3
```

`add` and `edit` open the note in `$EDITOR` with a short header for its details, then the markdown body:

```markdown
---
headline: Release checklist
project: MDO
task: MDO-42
tags: release, docs
pinned: false
file_name: release-checklist.md
---
- [ ] Tag the release
- [ ] Publish the gem
```

Notes linked to a task are listed under `tasku show ID`. Each note can be up to 100 KB. Don't need notes? `tasku config set notes off` hides the command.

---

### Stats

```bash
tasku stats
```

Shows totals broken down by status, priority, and project. Projects are listed in their colour, sorted from most to fewest tasks.

![Tasku Stats](screenshots/tasku-stats.png)

---

### User preferences

```bash
tasku config list                        # show all preferences
tasku config get list_spacing            # get a value
tasku config set list_spacing spacious   # set a value
```

![Tasku Config](screenshots/tasku-config.png)

| Key            | Values           | Default   | Description                          |
|----------------|------------------|-----------|--------------------------------------|
| `list_spacing` | `compact`, `spacious` | `compact` | Row spacing in task list        |
| `bar_project`  | `on`, `off`      | `on`      | Show project colour segment in bar   |
| `bar_priority` | `on`, `off`      | `on`      | Show priority colour segment in bar  |
| `bar_status`   | `on`, `off`      | `on`      | Show status colour segment in bar    |
| `notes`        | `on`, `off`      | `on`      | Markdown notes (`tasku note`)        |

Preferences are saved to `~/.tasku/config.json`.

---

### Raw SQL

```bash
tasku --sql "SELECT * FROM tasks WHERE priority = 'high' AND deleted_at IS NULL"
```

Deleted tasks and notes stay in the database with `deleted_at` set, so deletions can sync to Tasku Cloud. Add `deleted_at IS NULL` to see only live rows.

---

## Development

```bash
git clone https://github.com/tomdringer/tasku.git
cd tasku
bundle install
ruby -Ilib exe/tasku list
```

To rebuild the gem locally:

```bash
gem build tasku.gemspec && gem install tasku-*.gem
```

## Tasku Cloud

[Tasku Cloud](https://tasku.cloud/?utm_source=github&utm_medium=readme) is the companion web app for Tasku. It backs up your tasks and keeps them in sync across machines. See [Sync to Tasku Cloud](#sync-to-tasku-cloud-optional-free) for the setup steps.

**Free for individuals:** cloud backup and sync, no credit card required.
**Teams plan (coming 2027):** shared projects, task assignment, and an activity feed.

Your local SQLite database is always the source of truth. Tasku Cloud is an optional layer — removing it doesn't affect your data.

---

## Introducing Mado

[Mado](https://nerimasoft.co.uk/mado.html) is a native macOS terminal multiplexer releasing October 1st, with first-class Tasku integration built in. Your tasks, projects, and priorities live in the sidebar, always a glance away. Switch projects in the Tasku panel and Mado switches with you, restoring the exact pane layout you had open last time.

Both Tasku and Mado are maintained independently — you can use either with or without the other.

## License

MIT
