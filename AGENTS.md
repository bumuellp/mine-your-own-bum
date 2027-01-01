# Agent guide

A template for an on-demand Minecraft server at Hetzner Cloud. GitHub Actions runs OpenTofu to
create the machine and delete it again, and an optional Discord bot starts and stops it. Overview:
[README.md](README.md), details: [docs/](docs/).

## Layout

| Folder                     | Content                                                         |
| :------------------------- | :-------------------------------------------------------------- |
| `config/`                  | `settings.yaml` and the encrypted `secrets.enc.yaml`            |
| `iac/`                     | OpenTofu configuration, cloud-init, and scripts for the machine |
| `packer/`                  | Golden image                                                    |
| `golden-image/`            | What goes into the golden image, and its hash                   |
| `scripts/`                 | Checks before a start (`preflight.d/`) and helpers              |
| `.github/`                 | Workflows for start, stop and images, with their scripts        |
| `integrations/discord-bot` | Discord bot, Rust on Cloudflare Workers                         |
| `integrations/mc-agent`    | Rust program next to the game: console, logs, chat bridge       |
| `tests/shell`              | Tests for the shell scripts (`bats`)                            |

## Rules

- **Never lose the world.** The volume with the world stays when the machine is deleted. Nothing may
  delete or replace it as a side effect.
- **This is a public template.** No personal domains, IDs, player names or secrets. New settings go
  into `config/settings.example.yaml` and `docs/CONFIGURATION.md`, with a default that changes
  nothing for existing users.
- **Servers of other people update from here** through the template sync. Don't rename settings,
  secrets or resources in the OpenTofu state without a way to move over.
- Optional parts stay optional: the server has to start without the bot, agent, backup and golden
  image.
- No version or mod loader is hard-coded. They come from the settings.

## Checks

```bash
pre-commit run --all-files     # formatting, linters, secrets
bats tests/shell               # shell scripts
tofu -chdir=iac init -backend=false && tofu -chdir=iac validate
cargo test                     # in integrations/discord-bot and integrations/mc-agent
```

## Never without being asked

- Starting or stopping a server, `tofu apply` or `tofu destroy`, building images. They cost money or
  interrupt a game
- Decrypting or changing `config/secrets.enc.yaml`
- Merging pull requests

## Commits

[Conventional Commits](https://www.conventionalcommits.org), first line up to 72 characters. The
type decides the next version of the template: `fix`, `feat`, or `feat!` for changes users have to
react to.
