# labanos-platform

Shared platform for the solutions under labanos-projects: Google Cloud infrastructure as code, and (coming) a shared
PHP library, base container image and reusable GitHub workflows. See `CLAUDE.md` for how it fits together.

## First-time setup (once)
1. Google Cloud project `labanos-platform` with billing linked.
2. Run `bootstrap/bootstrap.sh` in Google Cloud Shell (upload the file, `bash bootstrap.sh`).
3. Add the four printed values as organisation variables in GitHub (labanos-projects → Settings → Secrets and
   variables → Actions → Variables).
4. From then on, changes in `infra/` are planned on pull requests and applied on merge to `main`.
