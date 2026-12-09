# No token in code or in a variable. With no token set, the provider asks the
# GitHub CLI (`gh auth token`) for the one you logged in with, so it only works
# from a laptop where `gh auth status` is green.
provider "github" {
  owner = var.github_owner
}
