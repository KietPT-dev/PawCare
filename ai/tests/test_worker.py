import importlib.util,pathlib
from unittest.mock import Mock
spec=importlib.util.spec_from_file_location("worker",pathlib.Path(__file__).parents[1]/"scripts/worker.py"); worker=importlib.util.module_from_spec(spec);spec.loader.exec_module(worker)
def test_v1_and_missing_are_skipped():
    assert worker.model_features({"payloadVersion":1,"features":{}}) is None
    assert worker.model_features({"payloadVersion":2,"features":{}}) is None
def test_dry_run_no_network(monkeypatch):
    net=Mock();monkeypatch.setattr(worker.requests,"request",net);monkeypatch.setattr(worker,"ENABLED",False);assert worker.request("GET","/x") is None;net.assert_not_called()
