# Machine handoff

Work is passed between Claude sessions on swin's machines (styx, void, hades)
through the private repo github.com/bjamex/handoff, cloned at
~/projects/handoff (if it's missing: `gh repo clone bjamex/handoff
~/projects/handoff`).

At the start of a session, `git -C ~/projects/handoff pull -q` and read
`machines/$(hostname).md`. If it has open tasks, mention them to the user in
a line or two before starting on their request, and ask before doing any.
The repo's CLAUDE.md has the conventions for adding and closing tasks.
