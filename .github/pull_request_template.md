<!-- Keep these five sections, in this order, and add no other "## " heading: put detail under
"### " headings inside a section. The Why job in CI holds a description to this shape. Text
before the first section is allowed. No "Generated with Claude Code" line, "Requested by" line or
claude.ai session or project link: the job fails a description that has one. -->

## Why

<!-- Which objective this serves, written as "Objective 2" (AGENTS.md states it), and what goes
wrong without it. -->

## What changes

<!-- The behavior, in a sentence or two, as Given/When/Then where it helps. -->

## Checks

<!-- Tick what ran and passed. Name any check that didn't run, and why. -->

- [ ] CI passes on the head commit: Repository, Transport, Safari page and Why
- [ ] A test fails without the change, or this says why none can
- [ ] The contract in the README is unchanged, or the matching swift-insteon change is linked

## Hardware test

Needed: <!-- "yes" when the change can alter whether a request reaches the service or what a device
is told; otherwise "no" and why not, on this line. -->

<!-- When needed, fill these in. CI keeps a ready pull request failing until "Head commit tested"
names its head commit. -->

- Head commit tested:
- Client, network and path (relay or direct):
- Devices and firmware:
- Plan and result:
- State the devices were left in:

## Open decisions

<!-- What the reviewer has to decide before merging, one per line, or "None". -->
