{
  runCommand,
  python3,
  git,
}:
runCommand "ai-skills-sync-check"
  {
    nativeBuildInputs = [
      python3
      git
    ];
    PYTHONDONTWRITEBYTECODE = "1";
  }
  ''
    python3 -B ${./sync.py} --help >/dev/null
    python3 -B -m unittest discover -s ${./.} -p 'test_sync.py' -v
    touch "$out"
  ''
