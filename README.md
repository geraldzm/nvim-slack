# nvim-slack

A Neovim plugin for interacting with Slack directly from your editor.

Maintained by [Gerald Zamora](https://github.com/geraldzm). This project started from [albertofp/nvim-slack](https://github.com/albertofp/nvim-slack) by Alberto Fontenelle Pluecker.

## Features

- Connect to Slack workspaces using Web API
- View channels and direct messages
- Send and receive messages
- Navigate with Vim keybindings
- Automatic updates with configurable polling interval
- Thread support for viewing and replying
- Emoji reactions

## Requirements

- Neovim 0.8+
- `curl` command available in PATH
- A personal Slack app with user token

### Optional Dependencies

- `curl` sends request headers on its stdin config, including when plenary.nvim is installed. plenary.curl is not used for HTTP.
- [snacks.nvim image](https://github.com/folke/snacks.nvim/blob/main/docs/image.md) previews a shared file. The chat and Enter-to-download work without it.

## Installation

Using [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  'geraldzm/nvim-slack',
  cmd = 'Slack',
  config = function()
    require('nvim-slack').setup({})
  end
}
```

`cmd = 'Slack'` keeps the plugin unloaded until you run `:Slack`. Do not put the token in this file. Use `~/.config/nvim/slack-token` or `SLACK_APP_TOKEN`, as described under Token Security. The value must be a User OAuth Token (`xoxp-`).

## Setup - Complete Authentication Guide

### Step 1: Create a Slack App (Required)

The app is just a container for OAuth configuration - you need it to get your user token.

1. Go to [api.slack.com/apps](https://api.slack.com/apps)
2. Click **"Create New App"**
3. Choose **"From scratch"**
4. Enter:
   - **App Name**: Something personal like "YourName Neovim" (e.g., "John's Neovim")
   - **Pick a workspace**: Select your workplace workspace
5. Click **"Create App"**

### Step 2: Configure OAuth Scopes

This tells Slack what your app can do as you.

1. In your app settings, click **"OAuth & Permissions"** in the left sidebar
2. Scroll down to **"Scopes"** section
3. Under **"User Token Scopes"**, click **"Add an OAuth Scope"** and add these permissions:

**Required Scopes:**
- `chat:write` - Send messages as you
- `channels:read` - List public channels
- `channels:history` - Read public channel messages
- `users:read` - Get user info (for @mentions)

**Recommended Additional Scopes:**
- `groups:read` - List private channels you're in
- `groups:history` - Read private channel messages
- `im:read` - List your DMs
- `im:history` - Read DM history
- `im:write` - Send DMs
- `mpim:read` - List group DMs
- `mpim:history` - Read group DM history
- `mpim:write` - Send group DMs
- `channels:write` - Join/leave channels
- `reactions:read` - See emoji reactions
- `reactions:write` - Add emoji reactions
- `files:read` - See files shared with you and download them
- `files:write` - Upload a clipboard image with a message
- `search:read.public` - Search public channels through Slack. `search:read.private`, `search:read.im`, and `search:read.mpim` cover the other chats. `<leader>fw` still searches recent messages in the channels already listed when those scopes are missing

Adding `files:read` to an app that is already installed requires reinstalling it to the workspace. Adding a search scope or `files:write` requires the same reinstall.

### Step 3: Install App to Workspace

1. Still in **"OAuth & Permissions"**, scroll to the top
2. Click **"Install to Workspace"** button
3. Slack will show you what permissions the app is requesting
4. Click **"Allow"**
5. You'll be redirected back to your app page

**Note**: If you see "Request to Install" instead, your workspace requires admin approval.

### Step 4: Get Your User OAuth Token

1. After installation, you're back on the **"OAuth & Permissions"** page
2. You'll now see a section called **"OAuth Tokens for Your Workspace"**
3. Copy the **"User OAuth Token"** - it starts with `xoxp-`
4. This is YOUR token that represents you in Slack

### Step 5: Configure the Plugin

Use the User OAuth Token in your Neovim config:

```lua
require('nvim-slack').setup({
  -- Your User OAuth Token from Step 4
  token = 'xoxp-...'
})
```

## Configuration Options

```lua
require('nvim-slack').setup({
  -- Optional when SLACK_APP_TOKEN or ~/.config/nvim/slack-token is set
  token = 'xoxp-...', -- Your Slack user token
  
  -- Optional (shown with defaults)
  sync_interval = 2,  -- How often to poll for updates (in seconds)
  api = {
    debug = false,
    request_timeout = 5000, -- ms
  },
  ui = {
    width = 80,
    height = 30,
    position = 'center',
    channel_width = 20,
    show_timestamps = true,
    date_format = '%d/%m/%y %H:%M',
    highlight_mentions = true,
    -- Spaces before the time, and before each message line.
    -- The line number column already leaves one space.
    -- A thread's first line still starts with ●.
    header_indent = 0,
    message_indent = 2,
  },
})
```

## Usage

### Commands

- `:Slack` - Open Slack buffer
- `:SlackConnect` - Connect to Slack workspace
- `:SlackDisconnect` - Disconnect from Slack
- `:SlackStatus` - Show connection status

### Keybindings

All keybindings work in normal mode unless specified otherwise.

#### Navigation Between Panes
The channel list, the chat, and the composer are ordinary Neovim windows, same as `:vsplit` and `:split`. Move with the keys you already use for splits. With vim-tmux-navigator that is `<Ctrl-h>`, `<Ctrl-j>`, `<Ctrl-k>`, and `<Ctrl-l>` in normal mode.

The direction is relative to the window you are in. From the chat, left moves to the channel list. From the channel list, left again leaves Neovim and selects the tmux pane on the left when there is one. The same rule applies down from the composer and right from the chat. `h`, `j`, `k`, and `l` stay inside the current pane. `n` in the chat leaves a thread.

`<leader>fw` on the channel list, the chat, a thread, or the composer searches messages across chats with Telescope. Each match shows the chat and the message. Enter opens that chat on the matching message. Messages sent after it stay in the chat. A thread reply opens that thread on the reply, and the rest of the thread stays on screen. This is normal mode only, so typing in the composer is unchanged, and the key is not set on ordinary buffers. Slack search is used when the token allows it. Otherwise the key searches recent messages in the channels already listed. Without Telescope the key does not search.

`<Ctrl-o>` and `<Ctrl-i>` are Neovim's jump list. Each channel and each thread is its own buffer, so a jump such as `gg` leaves that earlier line in the same chat behind the line you landed on, and opening another chat leaves both places behind. `<Ctrl-o>` goes back through them and `<Ctrl-i>` goes forward. A count repeats the jump, so `3<Ctrl-o>` goes back three places. Opening a different chat after you go back drops the places that were ahead of you. `j` and `k` move inside the chat and are not places of their own. `T` opens a dialog and does not change the chat, so `<Ctrl-o>` still walks the places you already had. `W` opens a dialog of your workspaces and does not change the chat until you press Enter. `n` leaves a thread for its channel, and `<Ctrl-o>` returns to that thread. These keys are not mapped by Slack. In a terminal `<Ctrl-i>` and Tab are the same key, and Tab in the composer still completes.

#### Channel List (left pane)
| Key | Action |
|-----|--------|
| `<Enter>` or `l` | Open the channel on the cursor line |
| `T` | Open the 20 newest threads in a Telescope dialog |
| `W` | Switch Slack workspace from a Telescope dialog |
| `r` | Refresh channel list |
| `<leader>fw` | Search messages across chats with Telescope |
| `:e` | Reload the open chat or thread |
| `q` | Close Slack |

The top of the message pane stays on screen. It shows the channel, and in a thread it also shows that thread. `n` leaves the thread. `T` opens a Telescope dialog of the 20 newest threads and leaves this chat on screen. The channel list, the chat, and the composer show relative line numbers. The time starts in the next column. The message text, a shared file, a reaction, and the reply count sit `message_indent` spaces in, which is 2. `header_indent` adds spaces before the time, which is 0. A thread's first line still starts with ●.

#### Messages View (right pane)
| Key | Action |
|-----|--------|
| `j` | Move down one line |
| `k` | Move up one line |
| `G` | Jump to bottom (latest message) |
| `T` | Open the 20 newest threads in a Telescope dialog |
| `W` | Switch Slack workspace from a Telescope dialog |
| `n` | Leave a thread and return to the channel |
| `i`, `a`, `I`, `A`, `o`, `O` | Edit your own message. On someone else's message, move to the composer |
| `r` | Refresh messages in current channel |
| `<leader>fw` | Search messages across chats with Telescope |
| `<leader>pm` | Copy the link to the message under the cursor |
| `:e` | Reload this chat or the open thread |
| `q` | Close Slack |

#### Message Actions (requires selected message)
| Key | Action |
|-----|--------|
| `t` | Reply to selected message in thread |
| `E` | Search emoji and react. Enter adds the highlighted one. A reaction you already added is listed first as remove |
| `<leader>pm` | Copy the link to the message under the cursor |
| `<Enter>` | On a Slack link to a message, open that message. On a `File:` line, download that file. A visual selection downloads only the file lines in it. On message text, update your message when you changed it, otherwise open the thread |
| `K` | On a `File:` line, preview that file. Enter still downloads it |

A shared file is a line under the message, `File: traces.zip  19 MB`. Press Enter on that line to download it. Select several file lines and press Enter to download only those. Each download shows a progress line with a bar and how much of the file has arrived. The file goes to `~/Downloads` when that folder exists, otherwise the current directory. An existing file is kept and the new one gets a numeric suffix.

`K` on that same line opens the file in a floating window from a temporary copy under Neovim's cache directory, kept by the Slack file id so the same file is not fetched again. That copy is not saved into Downloads. Escape closes the preview. Enter still downloads the file into `~/Downloads` when that folder exists, otherwise the current directory. Preview is optional and uses [snacks.nvim image](https://github.com/folke/snacks.nvim/blob/main/docs/image.md). It covers pdf, png, jpg, jpeg, gif, bmp, webp, tiff, heic, avif, mp4, mov, avi, mkv, and webm. It also opens markdown, html, norg, tsx, javascript, css, vue, svelte, scss, latex, and typst so snacks can render images and LaTeX math inside those documents. A zip is not previewed. Without snacks.nvim, `K` says preview is unavailable and the chat stays as it is. A terminal that cannot draw images does not change the download.

Your own messages can be edited in the chat. Move onto the text and change it. Enter while typing inserts a line. Press Esc, then Enter on the text, to send the update. Enter on a message you did not change opens its thread. Enter on a file line downloads the file. `<leader>pm` copies the Slack link for the message under the cursor. With Space as the leader, that chord is Space, then p, then m. A reply's link opens that reply in its thread. Enter on a Slack link to a message opens that message. A link into a thread opens the thread on that message. Earlier replies stay above it, and messages sent after it stay on screen, in the order they were sent. `Ctrl-O` returns to the place you left, which after a link is the message you were reading, and `Ctrl-I` comes back to the linked message. Other people's messages stay as they are.

`T` opens a Telescope dialog of the 20 most recent threads you follow, newest first. The chat stays where it is. The prompt and the rows stay on the left, and the preview on the right shows the newest messages in the thread under the cursor, not the start of the thread, in the same split Telescope uses for code. Type a regular expression in the prompt to narrow those rows. `mina.*task` keeps a row where mina appears and, later in that row, task. Matching ignores case. An unfinished pattern is treated as plain text. A thread outside those 20 is left out and is not looked up. Each row is where the thread is and the start of the thread. A thread with unread messages is drawn in a different color, and it also shows how many are new. The 20 newest come from a workspace search for recent thread messages, then one replies lookup each for the opening text and the new-reply count. The whole history and the files are not downloaded. When that search is unavailable, the rows come from one recent page of each channel and DM instead. That list is built in the background when the channels load, so the dialog opens with the 20 newest threads already there to search. Opening it again does not fetch them again, and letting time pass does not clear the list. A newer thread can take a place in that list. Enter closes the dialog and opens that thread. Closing the dialog without a choice leaves the chat that was open. Without Telescope, `T` says Telescope is required and the chat stays. `n` leaves an open thread and returns to its channel. `r` or `:e` reloads the open chat or thread. `:e` does that from the channel list, the chat, and the composer. Slack on the web keeps its own unread mark until you open the thread there.

`W` on the channel list or the chat opens a Telescope dialog of the Slack workspaces you configured. The chat stays on screen. Type in the prompt to narrow the names. Enter closes the dialog, authenticates as that workspace, and the channel list shows that workspace's channels. The previous workspace's chats are gone, and the channel list title shows the workspace name. Closing the dialog without a choice stays on the current workspace. A workspace that fails to authenticate leaves the current workspace on screen. Without Telescope, `W` says Telescope is required and does not switch. `W` is normal mode only. It is not set in the composer or on ordinary buffers.

#### Thread View
| Key | Action |
|-----|--------|
| `j`/`k` | Move down or up one line |
| `i`, `a`, `I`, `A`, `o`, `O` | Edit your own message. On someone else's message, move to the composer |
| `T` | Open the 20 newest threads in a Telescope dialog |
| `W` | Switch Slack workspace from a Telescope dialog |
| `n` | Go back to the channel |
| `t` | Reply to selected message in thread |
| `E` | Search emoji and react. Enter adds the highlighted one. A reaction you already added is listed first as remove |
| `<leader>pm` | Copy the link to the message under the cursor |
| `<Enter>` | On a Slack link to a message, open that message. On a `File:` line, download that file. A visual selection downloads only the file lines in it. On message text, update your message when you changed it, otherwise open the thread |
| `K` | On a `File:` line, preview that file. Enter still downloads it |
| `r` or `:e` | Reload this thread from Slack |
| `<leader>fw` | Search messages across chats with Telescope |
| `q` | Close Slack |

#### Input Area (bottom pane)
| Key | Mode | Action |
|-----|------|--------|
| `<Ctrl-Enter>` | Insert | Send message |
| `<Ctrl-v>` | Insert | Paste a clipboard image as `[Image #1]`. The next image is `[Image #2]`. Text pastes as text |
| `<Enter>` | Normal | Send message |
| `<leader>fw` | Normal | Search messages across chats with Telescope |
| `i` | Normal | Start typing |
| `:e` | Normal | Reload the open chat or thread |
| `<Esc>` | Insert | Stop typing |
| `@` | Insert | Mention someone by name |

Type `@` and pick a person from the completion menu (the same keys you use for other completions). The composer shows `@name`. The sent message notifies that person. `@here`, `@channel`, and `@everyone` are in the list too.

In the composer, `<Ctrl-v>` pastes an image from the clipboard as `[Image #1]`, and the next paste in that draft is `[Image #2]`. Sending uploads every image whose token is still in the draft and delivers those files with the typed text. The tokens are not part of the message. A message or an image shows the same progress line as a download while it is going out: a spinner, the name, a bar, the percent, and how many bytes have been sent. A thread reply delivers the files in that thread. Clipboard text, when there is no image, pastes as text. The upload needs the `files:write` user scope. An app that is already installed has to be reinstalled after that scope is added.

#### Global Commands
| Command | Action |
|---------|--------|
| `:Slack` | Open Slack interface (auto-connects if needed) |
| `:SlackConnect` | Manually connect to Slack |
| `:SlackDisconnect` | Disconnect from Slack |
| `:SlackStatus` | Show connection status |
| `:SlackDebug` | Test connection and show debug info |


## Important Notes About Authentication

### What You Need

- A Slack app (just as an OAuth container)
- User OAuth Token (`xoxp-...`) from OAuth & Permissions page
- User Token Scopes (not Bot scopes)

## Token Security

You can provide your token in several ways:

1. In the setup function (shown above)
2. Environment variable: `export SLACK_APP_TOKEN=xoxp-...`
3. File: `~/.config/nvim/slack-token`, one workspace per line. Each line is an `xoxp-` token and then an optional name. The first token is the workspace Slack connects to when it starts. A file with one token still connects to that workspace. A blank line, or a line that starts with `#`, is skipped. The dialog shows the name on the line. A line with no name shows the team name from Slack. The token is not shown. `setup({ token })` and `SLACK_APP_TOKEN` each supply that one workspace and are used instead of the file.

## Health Check

Run `:checkhealth nvim-slack` to verify your installation and configuration.

## Development Status

This plugin is in early development. Current features:
- ✅ Web API connection to Slack
- ✅ Three-pane UI (channels, messages, input)
- ✅ Configuration management
- ✅ Channel listing
- ✅ Message viewing with automatic updates
- ✅ Message sending
- ✅ Thread viewing and replying
- ✅ Emoji reactions
- ✅ Direct messages and group messages
- ✅ Switch workspaces from a Telescope dialog (`W`)

## Credits

Alberto Fontenelle Pluecker wrote the original plugin and published it at [albertofp/nvim-slack](https://github.com/albertofp/nvim-slack). That repository is the starting point for this one. Gerald Zamora maintains this copy.

## License

MIT. See [LICENSE](LICENSE).

Copyright (c) 2025 Alberto Fontenelle Pluecker  
Copyright (c) 2026 Gerald Zamora
