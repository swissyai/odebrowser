using System.Text.Json.Nodes;

using OdeCore.Application;
using OdeCore.Contracts;

using Xunit;

namespace OdeCore.Tests;

/// Folder sync diff, deterministic merge, conflict handling, dated local backup,
/// and security exclusions (no cookies, website data, passwords, passkeys, or
/// auto-trusted Boost scripts).
public sealed partial class BrowserContractsTests {
    [Fact]
    public void InspectAndMergeAddsSpacesFoldersDurableTabsAndBoostsWithoutClobberingLocalOpenTabs() {
        var (remoteSession, remoteSpace, _) = SavedSession();
        using var remote = new TestDevice(remoteSession["session"]!);
        var remoteWindow = remote.Showing(remoteSession["session"]!);
        var remoteFolder = Guid.NewGuid();
        var remoteSaved = Guid.NewGuid();
        var remotePinned = Guid.NewGuid();
        var remoteOpen = Guid.NewGuid();
        remote.Send(new OpenTab(remote.Workspace, remoteWindow, remoteSpace, remoteSaved,
            new TabContent("https://remote-saved.example/", null, "Remote Saved"), TabPlacement.Saved, null, false));
        remote.Send(new CreateFolder(remote.Workspace, remoteSpace, remoteFolder, TabPlacement.Saved, null,
            "Synced Docs", new BrandColor(0.3, 0.4, 0.9), "folder", [remoteSaved], false));
        remote.Send(new OpenTab(remote.Workspace, remoteWindow, remoteSpace, remotePinned,
            new TabContent("https://remote-pinned.example/", null, "Remote Pinned"), TabPlacement.Pinned, null, false));
        remote.Send(new OpenTab(remote.Workspace, remoteWindow, remoteSpace, remoteOpen,
            new TabContent("https://remote-open-ignored.example/", null, "Remote Open"), TabPlacement.Current, null, false));
        remote.Send(new SetSiteBoost(remote.Workspace, remoteSpace,
            Boost("remote-boost.example", css: "body { color: #222; }")));
        var extraSpace = Guid.NewGuid();
        remote.Send(new CreateSpace(remote.Workspace, remoteWindow, extraSpace));
        remote.Send(new SetSpaceIdentity(remote.Workspace, extraSpace, "Remote Extra", "sparkles", SpaceAccent.Teal));
        remote.Send(new OpenTab(remote.Workspace, remoteWindow, extraSpace, Guid.NewGuid(),
            new TabContent("https://extra-space.example/", null, "Extra"), TabPlacement.Saved, null, false));

        using var syncFolder = new BrowserDataFolder();
        using var backupFolder = new BrowserDataFolder();
        remote.Clock.Now = remote.Clock.Now.AddMinutes(5);
        var exported = remote.Query(new WriteExportFolder(remote.Workspace, syncFolder.Path));

        var (localSession, localSpace, _) = SavedSession();
        using var local = new TestDevice(localSession["session"]!);
        var localWindow = local.Showing(localSession["session"]!);
        var localOpenTab = Guid.NewGuid();
        var localSavedTab = Guid.NewGuid();
        var localOnlySpace = Guid.NewGuid();
        local.Send(new OpenTab(local.Workspace, localWindow, localSpace, localOpenTab,
            new TabContent("https://local-open.example/", null, "Local Open"), TabPlacement.Current, null, true));
        local.Send(new OpenTab(local.Workspace, localWindow, localSpace, localSavedTab,
            new TabContent("https://local-saved.example/", null, "Local Saved"), TabPlacement.Saved, null, false));
        local.Send(new CreateSpace(local.Workspace, localWindow, localOnlySpace));
        local.Send(new SetSpaceIdentity(local.Workspace, localOnlySpace, "Local Only", "leaf", SpaceAccent.Orange));

        var diff = local.Query(new InspectExportFolder(local.Workspace, syncFolder.Path));
        Assert.True(diff.HasChanges);
        Assert.Equal(Path.GetFileName(exported.Path), diff.ExportName);
        Assert.Equal(1, diff.SpacesAdded);
        Assert.Equal(1, diff.FoldersAdded);
        Assert.Equal(2, diff.TabsAdded);
        Assert.Equal(1, diff.BoostsAdded);

        local.Send(new MergeExportFolder(local.Workspace, exported.Path!, backupFolder.Path));

        var mergedSpaces = local.Authority.Current.Spaces;
        Assert.Contains(mergedSpaces, s => s.Settings.Name == "Remote Extra");
        Assert.Contains(mergedSpaces, s => s.Settings.Name == "Local Only");

        var mergedWork = mergedSpaces.Single(s => s.Id == localSpace);
        Assert.Contains(mergedWork.Tabs, t => t.Id == localOpenTab && t.Placement == TabPlacement.Current);
        Assert.DoesNotContain(mergedWork.Tabs, t => t.Url == "https://remote-open-ignored.example/");
        Assert.Contains(mergedWork.Tabs, t => t.Id == localSavedTab && t.Placement == TabPlacement.Saved);
        var syncedFolder = Assert.Single(mergedWork.Folders, f => f.Title == "Synced Docs");
        Assert.Contains(mergedWork.Tabs, t => t.SavedUrl == "https://remote-saved.example/" && t.FolderId == syncedFolder.Id);
        Assert.Contains(mergedWork.Tabs, t => t.SavedUrl == "https://remote-pinned.example/" && t.Placement == TabPlacement.Pinned);
        Assert.NotNull(mergedWork.Settings.Boosts?.For("remote-boost.example"));

        var afterDiff = local.Query(new InspectExportFolder(local.Workspace, syncFolder.Path, diff.ExportName));
        Assert.False(afterDiff.HasChanges);
    }

    [Fact]
    public void MergeResolvesTabAndBoostConflictsDeterministicallyUsingNewestTimestamps() {
        var (sessionDoc, spaceId, _) = SavedSession();
        var t0 = new DateTimeOffset(2026, 12, 1, 10, 0, 0, TimeSpan.Zero);

        using var remote = new TestDevice(sessionDoc["session"]!);
        var remoteWindow = remote.Showing(sessionDoc["session"]!);
        remote.Clock.Now = t0;
        var sharedSavedId = Guid.NewGuid();
        var localNewerSavedId = Guid.NewGuid();
        remote.Send(new OpenTab(remote.Workspace, remoteWindow, spaceId, localNewerSavedId,
            new TabContent("https://newer-local.example/", null, "Remote Older Title"), TabPlacement.Saved, null, false));
        remote.Send(new SetSiteBoost(remote.Workspace, spaceId, Boost("shared.example") with { IsDark = true }));
        remote.Clock.Now = t0.AddMinutes(30);
        // Open sharedSavedId later on remote so remote has a newer LastActivatedAt.
        remote.Send(new OpenTab(remote.Workspace, remoteWindow, spaceId, sharedSavedId,
            new TabContent("https://shared.example/", null, "Remote Newer Title"), TabPlacement.Saved, null, false));

        using var syncFolder = new BrowserDataFolder();
        using var backupFolder = new BrowserDataFolder();
        remote.Clock.Now = t0.AddHours(1);
        var exported = remote.Query(new WriteExportFolder(remote.Workspace, syncFolder.Path));

        using var local = new TestDevice(sessionDoc["session"]!);
        var localWindow = local.Showing(sessionDoc["session"]!);
        local.Clock.Now = t0;
        local.Send(new OpenTab(local.Workspace, localWindow, spaceId, sharedSavedId,
            new TabContent("https://shared.example/", null, "Local Older Title"), TabPlacement.Saved, null, false));
        local.Clock.Now = t0.AddHours(2);
        local.Send(new OpenTab(local.Workspace, localWindow, spaceId, localNewerSavedId,
            new TabContent("https://newer-local.example/", null, "Local Newer Title"), TabPlacement.Saved, null, false));
        local.Send(new SetSiteBoost(local.Workspace, spaceId, Boost("shared.example", enabled: false)));

        // Local baseline at t0 (before remote export at t0+1h): incoming Boost wins;
        // localNewerSavedId was activated at t0+2h so local wins, while sharedSavedId was
        // activated at t0+30m on remote vs t0 on local so remote wins.
        var diff = local.Query(new InspectExportFolder(local.Workspace, syncFolder.Path, LocalBaselineAt: t0));
        Assert.True(diff.HasChanges);
        Assert.Equal(1, diff.TabsUpdated);
        Assert.Equal(1, diff.BoostsUpdated);
        Assert.Equal(2, diff.ConflictsResolved);

        local.Send(new MergeExportFolder(local.Workspace, exported.Path!, backupFolder.Path, LocalBaselineAt: t0));
        var mergedSpace = local.Authority.Current.Spaces.Single(s => s.Id == spaceId);
        Assert.Equal("Remote Newer Title", mergedSpace.Tabs.Single(t => t.Id == sharedSavedId).Title);
        Assert.Equal("Local Newer Title", mergedSpace.Tabs.Single(t => t.Id == localNewerSavedId).Title);
        Assert.True(mergedSpace.Settings.Boosts?.For("shared.example")?.IsDark);

        // When localBaselineAt is newer than the remote export, older remote Boost never overwrites local.
        local.Send(new SetSiteBoost(local.Workspace, spaceId, Boost("shared.example", enabled: false)));
        var staleDiff = local.Query(new InspectExportFolder(local.Workspace, syncFolder.Path, LocalBaselineAt: t0.AddHours(3)));
        Assert.Equal(0, staleDiff.BoostsUpdated);
    }

    [Fact]
    public void MergeCreatesDatedLocalBackupBeforeApplyingAndAbortsIfBackupUnwritable() {
        var (remoteSession, remoteSpace, _) = SavedSession();
        using var remote = new TestDevice(remoteSession["session"]!);
        var remoteWindow = remote.Showing(remoteSession["session"]!);
        remote.Send(new OpenTab(remote.Workspace, remoteWindow, remoteSpace, Guid.NewGuid(),
            new TabContent("https://merged.example/", null, "Merged"), TabPlacement.Saved, null, false));

        using var syncFolder = new BrowserDataFolder();
        using var backupFolder = new BrowserDataFolder();
        remote.Clock.Now = remote.Clock.Now.AddMinutes(10);
        var exported = remote.Query(new WriteExportFolder(remote.Workspace, syncFolder.Path));

        var (localSession, localSpace, _) = SavedSession();
        using var local = new TestDevice(localSession["session"]!);
        var localWindow = local.Showing(localSession["session"]!);
        var localMarker = Guid.NewGuid();
        local.Send(new OpenTab(local.Workspace, localWindow, localSpace, localMarker,
            new TabContent("https://pre-merge.example/", null, "PreMerge"), TabPlacement.Saved, null, false));
        var preMergeCount = local.Authority.Current.Spaces.Single(s => s.Id == localSpace).Tabs.Count;

        string blockingFile = backupFolder.Write("not-a-directory", "x");
        Assert.IsType<ExportFolderUnwritable>(Assert.Throws<Rejected>(() =>
            local.Send(new MergeExportFolder(local.Workspace, exported.Path!, blockingFile))).Rejection);
        Assert.Equal(preMergeCount, local.Authority.Current.Spaces.Single(s => s.Id == localSpace).Tabs.Count);
        Assert.DoesNotContain(local.Authority.Current.Spaces.Single(s => s.Id == localSpace).Tabs,
            t => t.SavedUrl == "https://merged.example/");

        string targetBackupDir = Path.Combine(backupFolder.Path, "Backups");
        local.Send(new MergeExportFolder(local.Workspace, exported.Path!, targetBackupDir));

        var backups = ExportFolder.List(targetBackupDir);
        Assert.Single(backups);
        var backedUpSpaces = ReadBrowserData(Path.Combine(backups[0], ExportFormat.BrowserData.FileName));
        Assert.Contains(backedUpSpaces.Single(s => s.Settings.Name == "Reading").Tabs,
            t => t.SavedUrl == "https://pre-merge.example/");
        Assert.DoesNotContain(backedUpSpaces.Single(s => s.Settings.Name == "Reading").Tabs,
            t => t.SavedUrl == "https://merged.example/");
        Assert.Contains(local.Authority.Current.Spaces.Single(s => s.Id == localSpace).Tabs,
            t => t.SavedUrl == "https://merged.example/");
    }

    [Fact]
    public void MergeSkipsBackupAndChangesWhenFolderMatchesLocalOrSpaceIsLocked() {
        var (sessionDoc, _, _) = SavedSession();
        using var device = new TestDevice(sessionDoc["session"]!);
        using var syncFolder = new BrowserDataFolder();
        using var backupFolder = new BrowserDataFolder();
        var exported = device.Query(new WriteExportFolder(device.Workspace, syncFolder.Path));

        var diff = device.Query(new InspectExportFolder(device.Workspace, syncFolder.Path));
        Assert.False(diff.HasChanges);
        device.Send(new MergeExportFolder(device.Workspace, exported.Path!, backupFolder.Path));
        Assert.Empty(ExportFolder.List(backupFolder.Path));

        var guarded = GuardedSession();
        using var lockedDevice = new TestDevice(guarded);
        Assert.IsType<SpaceLocked>(Assert.Throws<Rejected>(() =>
            lockedDevice.Query(new InspectExportFolder(lockedDevice.Workspace, syncFolder.Path))).Rejection);
        Assert.IsType<SpaceLocked>(Assert.Throws<Rejected>(() =>
            lockedDevice.Send(new MergeExportFolder(lockedDevice.Workspace, exported.Path!, backupFolder.Path))).Rejection);
    }

    [Fact]
    public void FolderExportAndSyncExcludeSensitiveDataAndNeverAutoTrustCustomJs() {
        var (sessionDoc, spaceId, _) = SavedSession();
        using var device = new TestDevice(sessionDoc["session"]!);
        using var syncFolder = new BrowserDataFolder();
        using var backupFolder = new BrowserDataFolder();

        var baseline = device.Query(new WriteExportFolder(device.Workspace, syncFolder.Path));
        device.Send(new SetSiteBoost(device.Workspace, spaceId, Boost("visual-only.example", css: "body { zoom: 1.1; }")));
        Assert.NotEqual(baseline.Fingerprint, ExportFolder.Fingerprint(device.Authority.Current.Spaces));

        // Craft an incoming browser-data.json carrying customJs / approval flags & sensitive fields.
        var incomingJson = JsonNode.Parse(File.ReadAllText(Path.Combine(baseline.Path!, ExportFormat.BrowserData.FileName)))!.AsObject();
        incomingJson["exportedAt"] = ImportDate.UnixMilliseconds(device.Clock.Now.AddHours(2));
        var firstSpace = incomingJson["spaces"]!.AsArray()[0]!.AsObject();
        firstSpace["cookies"] = new JsonArray("session=secret");
        firstSpace["passwords"] = new JsonArray("hunter2");
        firstSpace["passkeys"] = new JsonArray("cred-1");
        firstSpace["boosts"] = new JsonArray(new JsonObject {
            ["site"] = "scripted.example",
            ["isEnabled"] = true,
            ["isDark"] = true,
            ["tintHue"] = 180,
            ["tintStrength"] = 0.2,
            ["brightness"] = 1,
            ["contrast"] = 1,
            ["hiddenSelectors"] = new JsonArray(),
            ["customCSS"] = "body { color: white; }",
            ["customJs"] = "alert('untrusted');",
            ["customJsApproved"] = true,
            ["isCustomJsApproved"] = true
        });
        string incomingFolder = Path.Combine(syncFolder.Path, ExportName(device.Clock.Now.AddHours(2)));
        Directory.CreateDirectory(incomingFolder);
        File.WriteAllText(Path.Combine(incomingFolder, ExportFormat.BrowserData.FileName), incomingJson.ToJsonString());

        var diff = device.Query(new InspectExportFolder(device.Workspace, syncFolder.Path));
        Assert.True(diff.HasChanges);
        Assert.Equal(1, diff.BoostsAdded);
        Assert.Equal(1, diff.UnapprovedScriptsSkipped);

        device.Send(new MergeExportFolder(device.Workspace, incomingFolder, backupFolder.Path));

        device.Clock.Now = device.Clock.Now.AddHours(3);
        var reExported = device.Query(new WriteExportFolder(device.Workspace, syncFolder.Path));
        string reExportedAll = string.Concat(Directory.EnumerateFiles(reExported.Path!).Select(File.ReadAllText));
        Assert.All(new[] { "customJs", "customJsApproved", "alert('untrusted')", "session=secret", "hunter2", "cred-1", "passkey", "credentialPreferences", "password" },
            forbidden => Assert.DoesNotContain(forbidden, reExportedAll, StringComparison.OrdinalIgnoreCase));
        Assert.True(device.Authority.Current.Spaces.Single(s => s.Id == spaceId).Settings.Boosts?.For("scripted.example")?.IsDark);
    }
}
