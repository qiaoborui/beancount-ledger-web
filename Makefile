.PHONY: install-dev verify fix

# Run the CI checks of the areas this change touches (scripts/verify.sh).
#   make verify            the areas this checkout changes against origin/main
#   make verify AREA=all   every area
# Xcode builds run on a Mac only with VERIFY_IOS_APP=1; otherwise CI runs them.
verify:
	@bash scripts/verify.sh $(if $(filter all,$(AREA)),--all,)

# Apply automatic fixes (formatting) to the changed files (scripts/fix.sh).
fix:
	@bash scripts/fix.sh

# Build the iOS app and install it on the connected iPhone (scripts/dev-install-ios.sh).
#   make install-dev              this checkout, uncommitted edits included
#   make install-dev PR=748       a pull request, built in a separate worktree
#   make install-dev REF=origin/main
# Optional: DEVICE=<name|UDID>, WAIT=<seconds to wait for a locked phone>, LAUNCH=0,
#   PROBE=1 (log dropped frames to the app's Library/Caches/motion-probe.log).
install-dev:
	@bash scripts/dev-install-ios.sh $(if $(PR),$(PR),$(REF))
