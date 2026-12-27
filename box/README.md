# Checks on a box you own

Run a repository's own check command on a Linux machine you control, from the committed `HEAD`, in a
fresh container. It uses SSH, Git and Docker only (plus Python 3 on your machine): no GitHub Actions,
no CI service and no GitHub credential on the box. To move to another machine, run `setup.sh` there and change one setting.

```sh
~/repos/workflow-kit/box/submit.sh --image node:24.18.0@sha256:<digest> --timeout 10 -- \
  bash -euc 'npm ci; npm run typecheck; npm test'
```

It prints `PASS` and exits 0 only when the command passed on the box. It exits 1 when the command failed
or ran out of time. It exits 2 when there is no verdict, such as a refusal, an unreachable box, no free
slot, a container that would not start or a dropped connection. The [Cloud Build launcher](../cloud-build/README.md)
uses the same three codes, so a wrapper can call either (there, a build that could not start is a 1). A wrapper must act on the exit code, never on
the output: a job can print `PASS` itself.

| Option | Meaning |
| --- | --- |
| `--image` | Image with your tools, pinned as `NAME@sha256:DIGEST`, or as the `sha256:ID` of an image built on the box |
| `--base` | Base of the history to include (default `origin/main`) |
| `--timeout` | Minutes for the whole job (default 30). The wait for a free slot and the checkout count against it, and the command is stopped when it runs out |
| `--run-arg` | One extra `docker create` option, written as `--name=value`, such as `--shm-size=2g`, `--volume=/a:/b` or `--read-only=true`. Repeat it for more. The launcher sets the name, entrypoint, working directory, CPU share and init itself and refuses those |

The repository appears at `/workspace` with `HEAD` checked out. `origin/main` points to the base.

## Set up once

1. Rent or plug in a machine with Ubuntu 24.04 and SSH access as root, or as a user who can run `sudo` without a password. Any provider works.
2. From a clone of this repository, prepare it, giving the public key that may submit jobs:

   ```sh
   ssh root@HOST bash -s -- "$(cut -d' ' -f1,2 ~/.ssh/id_ed25519.pub)" < box/setup.sh
   ```

   Where root cannot log in, as on most large clouds, use `ssh ubuntu@HOST sudo bash -s -- ...`.

   This installs Docker, Git and automatic security updates, adds the user `kit`, turns off password
   logins (it checks root and `kit`) and makes the firewall refuse inbound connections except SSH.
   Firewall rules you added earlier stay. If you reach root with a password
   today, give root a key first. A port that a container publishes is still reachable, because Docker bypasses the
   firewall. Each week it removes stopped containers, build cache and untagged images older than a week.
   Images with a name stay, so remove the ones you no longer use with `docker image rm`.
3. Add the box to `~/.ssh/config` under a name of your choice:

   ```
   Host ci-box
     HostName 203.0.113.10
     User kit
     IdentityFile ~/.ssh/id_ed25519
   ```

   The launcher never prompts. Run `ssh -o ControlPath=none ci-box true` once to accept the host key,
   and load a key that has a passphrase into `ssh-agent`. Then
   `ssh -o BatchMode=yes -o ControlPath=none ci-box true` must succeed without a prompt.
4. Create `~/.config/workflow-kit/box.json`. Do not commit it.

   ```json
   { "host": "ci-box", "slots": 2 }
   ```

5. Try it from any repository with nothing uncommitted. `ssh ci-box docker pull alpine` prints the
   digest. It should print `PASS`:

   ```sh
   ~/repos/workflow-kit/box/submit.sh --image alpine@sha256:<digest> --base HEAD -- true
   ```

`slots` is how many jobs run at once (default 1). Each job gets an equal share of the CPUs, rounded
down but at least one, and extra jobs wait for a free slot. The wait is not first come, first served. Use the same
`slots` value on every machine that submits.

## The kit's checks without GitHub Actions

The three security checks that `kit-checks.yml` runs on GitHub's runners (zizmor, actionlint and
gitleaks) also run on a box, from the tools' own images. CodeQL and the hygiene checks are not covered. Pin each image by the digest that `docker pull` prints on the box:

```sh
box=~/repos/workflow-kit/box/submit.sh
$box --image ghcr.io/zizmorcore/zizmor@sha256:<digest> --timeout 5 -- zizmor --offline .github/workflows
$box --image rhysd/actionlint@sha256:<digest> --timeout 5 -- actionlint
$box --image zricethezav/gitleaks@sha256:<digest> --timeout 5 -- gitleaks git --no-banner .
```

`gitleaks git` reads only the commits in the job's checkout: those since the merge base and about as many
before it. A repository with a `scorecard.yml` workflow needs the `-ignore` option that the kit's
`security.yml` passes to `actionlint`.

## Limits

- **Trusted code only.** A job is a container on a machine that stays up, not a new virtual machine.
  Code that escapes the container, or that you hand the Docker socket with `--run-arg`, controls the
  box and every later job. Never submit a pull request from someone else. Keep nothing else on the box.
- **No credentials on the box.** The launcher sends commits and gets a result. Post a commit status
  from your own machine, after it exits 0 or 1.
- **Committed files only.** Ignored files stay on your machine, and the launcher refuses to run with uncommitted or untracked files. The job sees the commits
  since the merge base and about as many before it. Git LFS objects and submodules are not included.
- **Your pre-push hook runs.** The launcher sends commits with `git push`, so the repository's
  `pre-push` hook runs for that push too. A hook that calls this launcher is refused, with exit 2,
  when it runs inside the launcher's own push. Make such a hook skip pushes that are not to `origin`.
- **The box keeps a copy.** `~/workflow-kit/repos` on the box holds each repository's full history up to
  the commits you sent, so later pushes are small. Delete a directory there to start again, and erase
  the disk before you give a machine up.
- **Your options can change the job.** A `--run-arg` that mounts something over `/workspace`, such as
  `--tmpfs=/workspace`, hides the checkout. The launcher checks the image, command and working
  directory, not every mount.
- **Setup checks the usual cases.** `setup.sh` reads the SSH settings for root, `kit` and the user who
  ran `sudo`. A host with its own `Match Address`, `AllowUsers` or firewall deny rules needs your own
  look. `ssh -o BatchMode=yes -o ControlPath=none ci-box true` from your machine is the proof that the key works.
- **Do not edit the launcher while it runs.** Bash reads a script as it goes, so a changed `submit.sh`
  can end a run with no verdict.
- **The time limit trusts the box's clock.** A clock that steps during a job can stretch the limit, or
  turn a timeout into "no verdict". It cannot turn a failure into a pass.
- **Stay connected.** Closing the terminal can stop the job. The box removes a job cut off this way when
  it next prints, or when its timeout passes. Run the launcher under `nohup` or `tmux` for long jobs.
- **A command the image lacks is a failure.** The container starts, cannot find the command and exits
  127, so the launcher exits 1.
- **The image needs `rm`.** Files a job writes as root are deleted by a root container from the
  same image. An image without `rm` leaves them on the box, with a warning.
- **Out of memory is a failure.** A command the kernel kills for using too much memory exits 137, and
  the launcher reports that as a failed check.
- **Private images.** Log the `kit` user in to your registry on the box first.
- **Advisory.** It posts nothing to GitHub.

`scripts/test-box.sh` tests the launcher without a box or network access.
