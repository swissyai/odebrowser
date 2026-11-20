using System.Buffers;
using System.Runtime.CompilerServices;
using System.Text.Json;
using System.Text.Json.Nodes;

using OdeCore.Contracts;

namespace OdeCore.Application;

internal static partial class StoredSessionCodec {
    #region Types

    private sealed record CachedSpaceCore(SpaceState Basis, byte[] Bytes);

    #endregion

    #region Variables

    private static readonly ConditionalWeakTable<SpaceState, byte[]> SpaceCoreCache = new();
    private static readonly ConditionalWeakTable<IReadOnlyList<TabState>, CachedSpaceCore> SpaceCoreByTabsCache = new();
    private static readonly ConditionalWeakTable<IReadOnlyList<TabState>, byte[]> TabListCache = new();
    private static readonly ConditionalWeakTable<IReadOnlyList<FolderState>, byte[]> FolderListCache = new();
    private static readonly ConditionalWeakTable<IReadOnlyList<SplitGroupState>, byte[]> SplitGroupListCache = new();
    private static readonly ConditionalWeakTable<IReadOnlyList<ArchivedTabState>, byte[]> ArchivedTabListCache = new();
    private static readonly ConditionalWeakTable<IReadOnlyList<HistoryEntryState>, byte[]> HistoryListCache = new();
    private static readonly ConditionalWeakTable<TabState, byte[]> TabCache = new();
    private static readonly ConditionalWeakTable<FolderState, byte[]> FolderCache = new();
    private static readonly ConditionalWeakTable<SplitGroupState, byte[]> SplitGroupCache = new();
    private static readonly ConditionalWeakTable<ArchivedTabState, byte[]> ArchivedTabCache = new();
    private static readonly ConditionalWeakTable<HistoryEntryState, byte[]> HistoryEntryCache = new();
    private static readonly ConditionalWeakTable<SpaceBranding, byte[]> BrandingCache = new();
    private static readonly ConditionalWeakTable<BrowsingPreferences, byte[]> BrowsingPrefsCache = new();
    private static readonly ConditionalWeakTable<CredentialPreferences, byte[]> CredentialPrefsCache = new();
    private static readonly ConditionalWeakTable<SpaceBoosts, byte[]> BoostsCache = new();
    private static readonly ConditionalWeakTable<AppPreferences, byte[]> AppPrefsCache = new();

    #endregion

    #region Actions - Fragment encoding

    /// Encodes `session`'s `core` part (with empty history arrays per Space),
    /// reusing cached UTF-8 fragments for unchanged Spaces, tabs, settings and
    /// preferences while matching `Encode(SessionState).ToJsonString()` byte-for-byte.
    internal static byte[] EncodeCoreBytes(SessionState session) {
        var buffer = new ArrayBufferWriter<byte>(4096);
        using var writer = new Utf8JsonWriter(buffer);
        writer.WriteStartObject();
        writer.WritePropertyName(Key.Spaces);
        writer.WriteStartArray();
        foreach (var space in session.Spaces)
            writer.WriteRawValue(EncodeSpaceCoreBytes(space), skipInputValidation: true);
        writer.WriteEndArray();
        if (session.DefaultSpaceId is { } defaultSpace) {
            writer.WritePropertyName(Key.DefaultSpaceId);
            WriteWrappedIdentity(writer, defaultSpace);
        }
        if (session.DisposableSeedMarker is { } marker)
            writer.WriteString(Key.DisposableSeedMarker, marker.ToString("D").ToUpperInvariant());
        if (session.SpaceDeletions.Count > 0) {
            writer.WritePropertyName(Key.SpaceDeletions);
            writer.WriteStartArray();
            foreach (var deletion in session.SpaceDeletions)
                writer.WriteRawValue(SerializeNode(Encode(deletion)), skipInputValidation: true);
            writer.WriteEndArray();
        }
        if (session.AppPreferences is { } preferences) {
            writer.WritePropertyName(Key.AppPreferences);
            writer.WriteRawValue(CachedBytes(AppPrefsCache, preferences, static p => SerializeNode(Encode(p))), skipInputValidation: true);
        }
        writer.WriteEndObject();
        writer.Flush();
        return buffer.WrittenSpan.ToArray();
    }

    /// Encodes one Space's `history.<spaceId>` part, reusing cached UTF-8
    /// fragments for unchanged `HistoryEntryState` items and lists while
    /// matching `EncodeHistory(history).ToJsonString()` byte-for-byte.
    internal static byte[] EncodeHistoryBytes(IReadOnlyList<HistoryEntryState> history) {
        if (HistoryListCache.TryGetValue(history, out var cached)) return cached;
        var bytes = EncodeArrayBytes(history, HistoryEntryCache, static entry => SerializeNode(Encode(entry)));
        HistoryListCache.AddOrUpdate(history, bytes);
        return bytes;
    }

    private static byte[] EncodeSpaceCoreBytes(SpaceState space) {
        if (SpaceCoreCache.TryGetValue(space, out var cached)) return cached;
        if (SpaceCoreByTabsCache.TryGetValue(space.Tabs, out var byTabs) && SameCoreShape(byTabs.Basis, space)) {
            SpaceCoreCache.AddOrUpdate(space, byTabs.Bytes);
            return byTabs.Bytes;
        }
        var settings = space.Settings;
        var buffer = new ArrayBufferWriter<byte>(2048);
        using var writer = new Utf8JsonWriter(buffer);
        writer.WriteStartObject();
        writer.WritePropertyName(Key.Id);
        WriteWrappedIdentity(writer, space.Id);
        writer.WritePropertyName(Key.Profile);
        writer.WriteStartObject();
        writer.WriteString(Key.Id, space.OwnProfileId.ToString("D").ToUpperInvariant());
        writer.WriteEndObject();
        writer.WriteString(Key.Name, settings.Name);
        writer.WriteString(Key.Symbol, settings.Symbol);
        writer.WriteString(Key.Accent, settings.Accent.Name);
        if (settings.Branding is { } branding) {
            writer.WritePropertyName(Key.Branding);
            writer.WriteRawValue(CachedBytes(BrandingCache, branding, static b => SerializeNode(Encode(b))), skipInputValidation: true);
        }
        writer.WritePropertyName(Key.Folders);
        writer.WriteRawValue(CachedListBytes(FolderListCache, space.Folders, FolderCache, static f => SerializeNode(Encode(f))),
            skipInputValidation: true);
        writer.WritePropertyName(Key.Tabs);
        writer.WriteRawValue(CachedListBytes(TabListCache, space.Tabs, TabCache, static t => SerializeNode(Encode(t))),
            skipInputValidation: true);
        writer.WritePropertyName(Key.SplitGroups);
        writer.WriteRawValue(
            CachedListBytes(SplitGroupListCache, space.SplitGroups, SplitGroupCache, static g => SerializeNode(Encode(g))),
            skipInputValidation: true);
        writer.WritePropertyName(Key.ArchivedTabs);
        writer.WriteRawValue(
            CachedListBytes(ArchivedTabListCache, space.ArchivedTabs, ArchivedTabCache, static a => SerializeNode(Encode(a))),
            skipInputValidation: true);
        writer.WritePropertyName(Key.History);
        writer.WriteStartArray();
        writer.WriteEndArray();
        writer.WritePropertyName(Key.BrowsingPreferences);
        writer.WriteRawValue(CachedBytes(BrowsingPrefsCache, settings.BrowsingPreferences, static p => SerializeNode(Encode(p))),
            skipInputValidation: true);
        writer.WritePropertyName(Key.CredentialPreferences);
        writer.WriteRawValue(
            CachedBytes(CredentialPrefsCache, settings.CredentialPreferences, static p => SerializeNode(Encode(p))),
            skipInputValidation: true);
        writer.WriteString(Key.AccessPolicy, SpaceAccessPolicies.Name(settings.AccessPolicy));
        writer.WriteBoolean(Key.IsSavedTabsExpanded, settings.IsSavedTabsExpanded);
        WriteOptionalDate(writer, Key.SavedTabsExpansionModifiedAt, settings.SavedTabsExpansionModifiedAt);
        WriteOptionalDate(writer, Key.CredentialsEnabledModifiedAt, settings.CredentialsEnabledModifiedAt);
        WriteOptionalDate(writer, Key.AccessPolicyModifiedAt, settings.AccessPolicyModifiedAt);
        if (settings.SeparatesPinnedTabs) writer.WriteBoolean(Key.SeparatesPinnedTabs, true);
        WriteOptionalDate(writer, Key.SeparatesPinnedTabsModifiedAt, settings.SeparatesPinnedTabsModifiedAt);
        WriteOptionalDate(writer, Key.ProtectionModifiedAt, settings.ProtectionModifiedAt);
        if (settings.Boosts is { } boosts) {
            writer.WritePropertyName(Key.Boosts);
            writer.WriteRawValue(CachedBytes(BoostsCache, boosts, static b => SerializeNode(Encode(b))), skipInputValidation: true);
        }
        if (space.Membership is { } membership) {
            if (membership.PrimaryId is { } primary) {
                writer.WritePropertyName(Key.PrimarySpaceId);
                WriteWrappedIdentity(writer, primary);
            }
            if (membership.SharedProfileId is { } profile)
                writer.WriteString(Key.SharedProfileId, profile.ToString("D").ToUpperInvariant());
            writer.WriteNumber(Key.MembershipModifiedAt, Seconds(membership.ModifiedAt));
        }
        writer.WriteEndObject();
        writer.Flush();
        var bytes = buffer.WrittenSpan.ToArray();
        SpaceCoreCache.AddOrUpdate(space, bytes);
        SpaceCoreByTabsCache.AddOrUpdate(space.Tabs, new CachedSpaceCore(space, bytes));
        return bytes;
    }

    private static bool SameCoreShape(SpaceState basis, SpaceState candidate) =>
        basis.Id == candidate.Id
        && basis.OwnProfileId == candidate.OwnProfileId
        && ReferenceEquals(basis.Settings, candidate.Settings)
        && ReferenceEquals(basis.Folders, candidate.Folders)
        && ReferenceEquals(basis.SplitGroups, candidate.SplitGroups)
        && ReferenceEquals(basis.ArchivedTabs, candidate.ArchivedTabs)
        && Equals(basis.Membership, candidate.Membership);

    private static byte[] CachedListBytes<T>(
        ConditionalWeakTable<IReadOnlyList<T>, byte[]> listCache,
        IReadOnlyList<T> items,
        ConditionalWeakTable<T, byte[]> itemCache,
        Func<T, byte[]> encodeItem) where T : class {
        if (listCache.TryGetValue(items, out var cached)) return cached;
        var bytes = EncodeArrayBytes(items, itemCache, encodeItem);
        listCache.AddOrUpdate(items, bytes);
        return bytes;
    }

    private static byte[] EncodeArrayBytes<T>(
        IReadOnlyList<T> items,
        ConditionalWeakTable<T, byte[]> itemCache,
        Func<T, byte[]> encodeItem) where T : class {
        if (items.Count == 0) return "[]"u8.ToArray();
        var buffer = new ArrayBufferWriter<byte>(items.Count * 128);
        using var writer = new Utf8JsonWriter(buffer);
        writer.WriteStartArray();
        for (int i = 0; i < items.Count; i++) {
            var item = items[i];
            writer.WriteRawValue(CachedBytes(itemCache, item, encodeItem), skipInputValidation: true);
        }
        writer.WriteEndArray();
        writer.Flush();
        return buffer.WrittenSpan.ToArray();
    }

    private static byte[] CachedBytes<T>(ConditionalWeakTable<T, byte[]> cache, T key, Func<T, byte[]> encode) where T : class {
        if (cache.TryGetValue(key, out var cached)) return cached;
        var bytes = encode(key);
        cache.AddOrUpdate(key, bytes);
        return bytes;
    }

    private static byte[] SerializeNode(JsonNode node) {
        var buffer = new ArrayBufferWriter<byte>(256);
        using var writer = new Utf8JsonWriter(buffer);
        node.WriteTo(writer);
        writer.Flush();
        return buffer.WrittenSpan.ToArray();
    }

    private static void WriteWrappedIdentity(Utf8JsonWriter writer, Guid id) {
        writer.WriteStartObject();
        writer.WriteString(Key.RawValue, id.ToString("D").ToUpperInvariant());
        writer.WriteEndObject();
    }

    private static void WriteOptionalDate(Utf8JsonWriter writer, string key, DateTimeOffset? member) {
        if (member is { } date) writer.WriteNumber(key, Seconds(date));
    }

    #endregion
}
