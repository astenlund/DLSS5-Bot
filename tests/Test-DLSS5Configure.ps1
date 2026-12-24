# Loaded by the release suite: the case about the DLSS mission's approval mode, target and seed.
Invoke-PluriBotCase 'configure release missions declare their approval mode and target' {
    $project = $script:CandidateIdentity.Project
    Assert-PluriBotEqual $project.ApprovalMode 'default' 'The DLSS mission does not ship approval mode default.'
    Assert-PluriBotEqual @($project.Target).Count 1 'The DLSS mission does not declare one target check.'
    Assert-PluriBotEqual $project.Target[0].Present '*.exe' 'The DLSS target does not look for an executable.'
    Assert-PluriBotEqual $project.Target[0].Depth 2 'The DLSS target does not search two folder levels.'
    Assert-PluriBotEqual ([string]::Join(',', $project.Target[0].Except)) 'unins*,crash*,report*,setup*,install*,launcher*,vc_redist*,dxsetup*' 'The DLSS target exclusions differ from the fingerprint''s.'
    Assert-PluriBotEqual $script:CandidateIdentity.Seed $null 'The DLSS mission ships a seed.'
}
