# Improvements log

Branch `improvements/ux-and-api-polish` (from `main` at `f564ba3a`). Nothing is pushed or deployed.

What was wrong or missing, and what a person sees now. All changes are in the dashboard SPA; the API is unchanged.

## How it was checked

- SPA: 1128 tests pass, type-check and production build are clean, lint shows the same 38 problems as `main`.
- Clicked through in a browser against a local API with a stand-in model, so real model output, image generation
  and Ila's building tools were not exercised.
- Not checked on phone widths or in the native app.

## Worth doing next

- Regenerate a reply, and edit and resend a message (needs API support).
- Short generated chat titles instead of the first message (API).
- Copy buttons in the embed widget, which your customers' visitors see.
- A Retry button when a conversation fails to load, instead of "Conversation not found".

## Chat

1. **Copy, timestamps and code headers.** Replies had no way to be copied, code blocks had no copy button or
   language label, and no message showed when it was sent. Every code block now has a header with its language and
   a copy button; every message has a copy button and time (on hover with a mouse, always on touch). Finished code
   blocks are no longer re-highlighted on every streamed chunk, and the typing caret sits at the end of the text.

2. **Chat no longer loses or strands anything.** Verified in the browser against a local stack.
   - Stop or a failure used to leave a half reply with a blinking cursor and spinning tools, erased by the next
     message. It now stays, marked "Stopped before finishing · not saved".
   - A send that failed, or hit a reply already running, cleared the box. Text, images, documents and a
     half-filled form now come back.
   - Unsent text is kept per conversation across reloads and navigation (start page too).
   - Images attached on the start page were silently dropped. They now upload.
   - Scrolling up during a reply was pulled back to the bottom within 80px. Any upward scroll now lets go.
   - A dropped connection showed "Failed to fetch" although the reply was still running; the page now picks the
     stream up where it broke, and reconnects no longer duplicate text.
   - A file dropped outside the composer opened in the browser and left the app. The whole chat pane takes it.

3. **Chat history beside the conversation.** Switching chats meant going back to the list. A panel now lists
   chats under Today, Yesterday and so on, with "New chat", search, older pages and delete (confirmed). It can be
   hidden, and remembers that. Also: the classic list view deleted on one click with no confirmation; it asks now.
   - Switching from one chat to another could briefly show the previous chat's messages, attachments or canvas
     under the new one. Each chat now opens with a clean view.

## Getting around

4. **⌘K is now a command palette.** It only found agents. It now searches agents, chats (by title) and pages, and
   offers "New chat", "New agent" and automation templates before you type. Arrow keys and Enter drive it.

## Build with Ila

5. **Start from a goal, not an empty form.** The page asked only for a provider and a model. It now asks what you
   want to build, offers four starting points (website support agent, lead capture, team knowledge, daily lead
   summary), and sends your goal to Ila as the first message. The provider and model are prefilled from your last
   build, or when there is only one choice.

## Fixes

6. **Page titles.** The header said "Dashboard" on Build with Ila and Leads, and "Agent Overview" on the new-agent
   and marketplace pages. Every page is now named.
7. **Invalid markup warnings** on Build and Leads: the loading spinner put a `<div>` inside a paragraph.
8. **First message vanishing (seen in development).** The transcript loads twice under React's development mode,
   and the slower copy could overwrite the message just sent. A superseded load is now ignored.

