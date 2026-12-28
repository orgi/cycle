import 'services/external_url.dart';

/// Radl's public GitHub page: the source code (GPL — the app-store permission in
/// NOTICE.md requires it to stay public) and the one place where riders post
/// problems, ideas and questions (issue forms in `.github/ISSUE_TEMPLATE/`).
///
/// No donation link here, deliberately: donations happen outside the app
/// (GitHub Sponsors on the repository page) — see "Store release &
/// monetisation" in CLAUDE.md.
final Uri projectRepoUri = Uri.parse('https://github.com/orgi/cycle');

/// The issues list: existing posts first (a 👍 beats a duplicate), with the
/// "New issue" button leading to the Problem / Idea / Question forms.
final Uri projectIssuesUri = Uri.parse('https://github.com/orgi/cycle/issues');

/// Opens [projectIssuesUri] in the browser.
Future<bool> openProjectIssues() => openExternalUrl(projectIssuesUri);

/// Opens [projectRepoUri] in the browser.
Future<bool> openProjectRepo() => openExternalUrl(projectRepoUri);
