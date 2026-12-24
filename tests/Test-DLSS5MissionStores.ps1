# Loaded by the release suite: the cases about the memory stores that the DLSS mission declares and the placeholders its template names.
Invoke-PluriBotCase 'mission stores the DLSS mission declares its three stores and its display check' {
    Assert-PluriBotEqual (@($script:CandidateIdentity.Project.Stores.Keys) -join ',') 'target,machine,knowledge' 'The published DLSS mission does not declare its stores explicitly.'
    Assert-PluriBotEqual ((@($script:CandidateIdentity.Project.PostRunChecks)) -join ',') 'display-targets' 'The published DLSS mission does not declare its check explicitly.'
}

Invoke-PluriBotCase 'mission stores the DLSS template names every declared store and places the generated rules once' {
    $missionText = $script:PackageUtf8.GetString([byte[]]$script:CandidateIdentity.MissionFiles['MISSION.md'])
    foreach ($placeholder in 'game_notes_path', 'machine_notes_path', 'project_knowledge_path') {
        Assert-PluriBotTrue $missionText.Contains("{{$placeholder}}", [StringComparison]::Ordinal) "The DLSS template does not name {{$placeholder}}."
    }
    Assert-PluriBotEqual ([regex]::Matches($missionText, [regex]::Escape('{{stores}}')).Count) 1 'The DLSS template does not place the generated store rules exactly once.'
    Assert-PluriBotTrue (-not $missionText.Contains('External notes write safety', [StringComparison]::Ordinal)) 'The DLSS template still carries the write safety block.'
}
