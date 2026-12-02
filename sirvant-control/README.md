# Sirvant Control Room (Zeron Plugin)

Native Zeron sidebar page + titlebar status HUD for [Sirvant](https://work.sirv.studio/sirvant/runs).

## Features

- **Needs You tab + Quick Triage modal (`Ctrl+Shift+S` / `Cmd+Shift+S`):**
  - Live pending **Approvals** with inline **Approve** and **Deny** buttons (no browser switch needed).
  - Live **Blocked**, **Failed**, **Evidence gap**, and **Stale** runs with inline **Acknowledge** and 1-click **Open run**.
- **Runs tab:** Recent and active Sirvant invocations across PRs, tasks, Slack, and schedules with status badges and 1-click browser links.
- **Model Pool tab:** Your server-side Sirvant model accounts, weekly quota %, `Sign-in due` warnings, and Admin Pool status (active concurrency & cooldowns).
- **Desktop notifications:** Fires immediately when new approvals, failures, or `sign_in_due` alerts appear.

## Security

Network access is pinned strictly to `work.sirv.studio`, with zero shell commands.
