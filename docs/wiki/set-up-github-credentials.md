# Set up the GitHub credentials

Four variables in `.env` connect a box to a GitHub account: `GITHUB_TOKEN`, `GIT_AUTHOR_NAME`, `GIT_AUTHOR_EMAIL` and `GIT_SIGNING_SSH_KEY`. This page shows how to make each value. On a VM the same variables go in `/etc/devaloy/env`, and on an Upstash Box they go in the installer's environment. All four are optional, but without a token and an identity every commit on the box fails with `Author identity unknown`.

## What each variable does

| Variable | Effect on the box |
|---|---|
| `GITHUB_TOKEN` | Logs in `gh` and `git push` over HTTPS with no browser. Written to `~/.devaloy_secrets` and to `~/.config/gh/hosts.yml`. |
| `GIT_AUTHOR_NAME` | `user.name`. Empty means the name of the account that owns `GITHUB_TOKEN`. |
| `GIT_AUTHOR_EMAIL` | `user.email`. Empty means that account's `ID+login@users.noreply.github.com` address. |
| `GIT_SIGNING_SSH_KEY` | Base64 of a passphrase-less OpenSSH private key. Turns on SSH signing for commits and tags, so GitHub marks them Verified. |

`step_git` in `lib/steps/git.sh` applies the identity and the signing key on every boot.

## 1. Make the GitHub token

Use a classic personal access token.

1. Open https://github.com/settings/tokens/new.
2. Type a note that names the box, for example `devaloy-<box-name>`.
3. Set an expiry date that you are willing to rotate.
4. Select these scopes:

   | Scope | Why the box needs it |
   |---|---|
   | `repo` | Clone and push, including private repos |
   | `read:org` | See repos that an organization owns |
   | `workflow` | Let an agent edit `.github/workflows` |
   | `admin:ssh_signing_key` | Let the boot register the signing key from step 3 |
   | `gist` | Let an agent upload images to a gist and link them in GitHub issues |

5. Click **Generate token**.
6. Copy the `ghp_...` value into `GITHUB_TOKEN=`. GitHub shows the value only once.

To add a scope to a classic token that you already use, open the token at https://github.com/settings/tokens, select the scope, and click **Update token**. The `ghp_...` value stays the same, so `.env` needs no change.

A fine-grained token also works. Give it the repository permissions **Contents**, **Issues** and **Pull requests**, and the account permissions **Gists** and **SSH signing keys**, each with read and write access. You then have to add every new repo to the token by hand.

Do not use the output of `gh auth token`. That is a `gho_` OAuth token issued to the GitHub CLI app, not a personal access token. It does not appear on the tokens page, its scopes change only through a new browser login, and revoking it logs `gh` out on every machine where you use it.

## 2. Choose the git identity

You can leave `GIT_AUTHOR_NAME` and `GIT_AUTHOR_EMAIL` empty. The boot then asks GitHub who owns `GITHUB_TOKEN` and uses that account's name and noreply address.

To set them yourself, use the noreply address. GitHub always treats it as verified, and a Verified badge needs a verified email on the commit.

1. Print your user ID, login and name on a machine where `gh` is logged in:

   ```sh
   gh api user --jq '"\(.id)+\(.login)@users.noreply.github.com  name: \(.name)"'
   ```

   Without `gh`, run `curl -s https://api.github.com/users/<login>` and read the `id` field.

2. Put the values in `.env`:

   ```
   GIT_AUTHOR_NAME=Your Name
   GIT_AUTHOR_EMAIL=1234567+yourlogin@users.noreply.github.com
   ```

The same address is listed at https://github.com/settings/emails, under **Keep my email addresses private**.

## 3. Make the signing key

`GIT_SIGNING_SSH_KEY` takes the base64 of a **private** OpenSSH key, on one line, with **no passphrase**. Nothing on the box can answer a passphrase prompt, so the boot rejects an encrypted key.

Make a new key that is used only for signing. The box keeps it without a passphrase in the home volume, so it should not also be able to log in to your servers. Reusing your existing key also works; see [Reuse an existing key](#reuse-an-existing-key).

1. Make the key on your laptop:

   ```sh
   ssh-keygen -t ed25519 -N '' -C "devaloy signing" -f ~/.ssh/devaloy-signing
   ```

2. Encode the private half on one line.

   On Linux:

   ```sh
   base64 -w0 ~/.ssh/devaloy-signing
   ```

   On macOS:

   ```sh
   base64 -i ~/.ssh/devaloy-signing | tr -d '\n'
   ```

3. Paste the output into `GIT_SIGNING_SSH_KEY=`. A correct value is several hundred characters long and decodes to a `BEGIN OPENSSH PRIVATE KEY` block. A value of about 100 characters is the `.pub` file, and the boot rejects it.

4. Register the public half on GitHub as a **signing** key. If `GITHUB_TOKEN` has the `admin:ssh_signing_key` scope, the boot does this for you. Otherwise open https://github.com/settings/ssh/new, set **Key type** to **Signing Key**, and paste the contents of `~/.ssh/devaloy-signing.pub`.

GitHub checks signatures only against keys listed as signing keys. A key that is on your account only for authentication does not verify commits, so a reused key has to be listed under both types.

### Reuse an existing key

If you want to sign with the key you already use, encode that key instead, for example `~/.ssh/id_ed25519`. If it has a passphrase, copy it and remove the passphrase from the copy, then encode the copy:

```sh
cp ~/.ssh/id_ed25519 /tmp/devaloy-key
ssh-keygen -p -N '' -f /tmp/devaloy-key
base64 -w0 /tmp/devaloy-key    # macOS: base64 -i /tmp/devaloy-key | tr -d '\n'
rm /tmp/devaloy-key
```

## 4. Example `.env` lines

```
GITHUB_TOKEN=ghp_xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
GIT_AUTHOR_NAME=Your Name
GIT_AUTHOR_EMAIL=1234567+yourlogin@users.noreply.github.com
GIT_SIGNING_SSH_KEY=LS0tLS1CRUdJTiBPUEVOU1NIIFBSSVZBVEUgS0VZLS0tLS0K...
```

Redeploy the box after you change any of them. For the container that is `docker compose up -d`; on a VM it is `sudo systemctl restart devaloy-boot`.

## 5. Check the result

On the box:

```sh
gh auth status                      # a valid token, read from GITHUB_TOKEN
git config --global user.email      # the address from step 2
git config --global commit.gpgsign  # true
```

Then make a commit in a repo you own and push it. GitHub should show the commit as **Verified**.

If the boot rejects the signing key, it says why on the container's stdout. Read it with `docker compose logs devaloy` on the Docker host, or `journalctl -u devaloy-boot` on a VM. The message does not reach an SSH session on the box.

## Revoke the credentials

Clear the variable and redeploy. On every boot the box deletes and rewrites `~/.devaloy_secrets`, `~/.config/gh/hosts.yml` and `~/.ssh/devaloy_signing`, so a cleared variable leaves nothing behind. Clearing `GIT_SIGNING_SSH_KEY` also turns `commit.gpgsign` and `tag.gpgsign` back off, so later commits do not fail on a missing key.

Also revoke the token at https://github.com/settings/tokens and delete the signing key at https://github.com/settings/keys if the box is gone for good. Until then, treat the home volume as holding live credentials.

## Related pages

- [Reference: environment variables](reference.md#environment-variables)
- [Set up the Cloudflare API token](set-up-the-cloudflare-token.md)
