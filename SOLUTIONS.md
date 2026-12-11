# Lab 36 solutions

**Spoilers.** Try each ticket first. The point is the investigation, not the answer.

---

## Scenario 1 — No loopback

**Cause:** Shared Server Lockdown contains only user settings and is linked to Servers. c.jones lives in Users › Contractors, so normal processing never applies a GPO linked to Servers to that account. Loopback isn't turned on for APP01.

**Evidence:** As c.jones on APP01, `gpresult /r /scope user` doesn't list Shared Server Lockdown. As admin, `gpresult /r /scope computer` shows no loopback setting.

**Fix:** Link **Shared Server Loopback** (or any GPO that sets **Configure user Group Policy loopback processing mode**) to Servers. Choose **Merge** so contractors keep their normal user policy and gain the lockdown. Sign c.jones out and back in.

**Trap:** Don't link the lockdown GPO to Users › Contractors. That locks contractors down on *every* computer they use, not just APP01, and Verify fails.

---

## Scenario 2 — Loopback in the wrong place

**Cause:** Someone linked the loopback GPO to the Contractors OU. Loopback is a **Computer Configuration** setting, and that OU contains no computers, so nothing applies it.

**Fix:** Link the loopback GPO to Servers, where APP01 is. Remove the link from Contractors.

**Rule:** A computer setting only works in a GPO linked where the computer's account is.

---

## Scenario 3 — User settings disabled

**Cause:** Shared Server Lockdown's **GPO Status** was set to **User configuration settings disabled**, a common "speed-up" tweak. Loopback still runs, but this GPO has no user settings left to apply.

**Evidence:** In GPMC, the GPO's **Details** tab shows the status. `gpresult /r /scope user` for c.jones doesn't list the GPO.

**Fix:** Set GPO Status back to **Enabled**.

**Rule:** Microsoft notes that both halves of a loopback GPO must be enabled. Only disable a GPO half when it's really empty.

---

## Why security filtering matters here

The lockdown applies only to members of **Contractors**, through security filtering on the GPO. With loopback, user settings are still filtered by the *user*. That's why CORP\Administrator keeps a normal desktop on APP01. Without the filter, Merge mode would lock down admins too.
