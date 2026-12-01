"""Regression for retirement of the legacy movie backend; no host/provider calls."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
WORKFLOW = ROOT / ".github/workflows/torrent-tv-hostops.yml"
SOURCE_CI = ROOT / ".github/workflows/tv-p2-source-ci.yml"


class ProductionMovieDispatchTests(unittest.TestCase):
    def test_legacy_backend_is_not_routed(self):
        source = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("if ($jobId -cin @('production-movie','production-movie-v2')) { throw 'FLOW3_LEGACY_RETIRED' }", source)
        self.assertNotIn("$branch = 'hostops/production-movie-v2'", source)
        self.assertNotIn("7ec2eccfba633625d845b37264d44083173fb576", source)
        self.assertIn("branch head differs from approved exact SHA", source)

    def test_dynamic_movie_check_and_play_use_fixed_branch_not_legacy_route(self):
        source = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("/tv-hostops agy-movie ", source)
        self.assertIn("$branch = 'hostops/owner-laptop-ops-dispatch'", source)
        self.assertIn("$jobId = 'owner-laptop-ops-dispatch'", source)
        self.assertIn("agy-movie ([0-9a-f]{40}) (check|play) (-|[0-9]{4})", source)

    def test_source_ci_no_longer_checks_out_retired_movie_backend(self):
        source = SOURCE_CI.read_text(encoding="utf-8")
        self.assertNotIn("7ec2eccfba633625d845b37264d44083173fb576", source)
        self.assertNotIn("TTV_PRODUCTION_MOVIE_SOURCE", source)
        self.assertIn("python3 -m unittest discover -s poc/p2-source", source)


if __name__ == "__main__":
    unittest.main()
