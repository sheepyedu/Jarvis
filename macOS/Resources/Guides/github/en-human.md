# GitHub

Bring commits, issues, pull requests and reviews from chosen GitHub repositories into your reviews using a Fine-grained personal access token.

## What to do

1. In MemoraX Work, open Connectors → GitHub → Set up. Choose Access token and click Open provider to reach the token settings on GitHub.

2. On GitHub, sign in, open your profile menu and choose Settings → Developer settings → Personal access tokens → Fine-grained tokens. Click Generate new token.

3. On the token form, enter a recognizable token name, choose an expiration date and set Resource owner to the person or organization that owns the repository.

4. On the token form, under Repository access choose Only select repositories and add the repositories. Set the read permissions described below. Review the selection, click Generate token and copy the new token.

5. In MemoraX Work, paste the token into GitHub personal access token and click Verify & save. Treat it like a password and use only the designated field.

![Verify your access token](../../GuideImages/github/token.png)

6. In MemoraX Work, click Load choices if needed and verify the account. Search by owner/repository and select the matching entries.

![Choose repositories](../../GuideImages/github/repositories.png)

7. In MemoraX Work, click Save & sync. Check the numbers added and removed, then click Confirm. When you change the selection later, keep all the items you still want checked. MemoraX Work may clear local copies of excluded items.

## Permissions

1. In the token’s Permissions section, add repository permissions. Set Contents, Issues, Pull requests and Discussions to Read-only. Keep Metadata read access for repository details.

2. On the GitHub organization page, complete single sign-on if required. If the token is Pending, wait for the organization owner’s approval, then click Reload in MemoraX Work.

## Access and limits

The first sync can include default branch history and visible comments, reviews and discussions. Contents permission grants read access to repository contents, so check the repository list carefully.

## Verification

In MemoraX Work, click Done to return to the list and reopen the source. Its Last successful sync should now show the time of your test.

In MemoraX Work, if a private repository is missing, check its owner, token expiry, repository selection and organization approval.

In MemoraX Work, scheduled sync defaults to every 20 minutes. Click the interval on the card to change it, or choose On demand to refresh manually. Existing settings are kept.
