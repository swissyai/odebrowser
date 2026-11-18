using OdeCore.Application;
using OdeCore.Domain;

namespace OdeCore.Contracts;

/// Sets the app-wide behavior preferences. The persistent workspace keeps
/// them on this device; they never sync. The translation rules keep to the
/// rule set's own limits, the palette names each kind of result once, and
/// the sites without previews are spelled as sites. Turning off remembering
/// what pages played forgets what history kept of it.
public sealed record SetAppPreferences(Guid WorkspaceId, AppPreferences Preferences) : SessionIntent(WorkspaceId) {
    #region Actions - Session

    internal override SessionEdit? Edit(NativeSessionAuthority workspace, SessionTurn turn) {
        workspace.RequirePreferenceOwner();
        var preferences = Preferences with {
            TranslationRules = AutomaticTranslationRules.Restore(Preferences.TranslationRules).Rules,
            Palette = Preferences.Palette.Restored(),
            TabPreviews = Preferences.TabPreviews.Restored(),
            Focus = Preferences.Focus?.Restored()
        };
        var edit = workspace.Preferred(turn.Basis, preferences);
        // Turning off remembering what pages played forgets what was kept.
        bool forgetsMedia = (turn.Basis.AppPreferences ?? AppPreferences.Default).RemembersMedia && !preferences.RemembersMedia;
        return forgetsMedia ? edit with { Stores = store => store.ForgetMedia() } : edit;
    }

    #endregion
}
