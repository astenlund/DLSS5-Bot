# The case about the DLSS package's own files.
Invoke-PluriBotCase 'package release file is a sectioned dlss5 package in published form' {
    $identity = $script:CandidateIdentity
    Assert-PluriBotEqual $identity.MissionId 'dlss5' 'The candidate mission is not dlss5.'
    Assert-PluriBotTrue $identity.State.Empty 'The candidate does not ship with an empty state section.'
    Assert-PluriBotEqual $identity.PublishedSha256 $identity.Sha256 'The candidate is not its own published form.'
    Assert-PluriBotTrue $identity.Project.Rerun 'The DLSS mission is not rerunnable.'
    foreach ($name in @('MISSION.md', 'PROJECT.json', 'INSTRUCTIONS.cleanup-boundary.md', 'INSTRUCTIONS.settings-optimization.md', 'INSTRUCTIONS.local-runtime-build.md', 'INSTRUCTIONS.bootstrap-changes.md')) {
        Assert-PluriBotTrue $identity.MissionFiles.Contains($name) "The DLSS mission lacks $name."
    }
}
