using OdeCore.Application;

namespace OdeCore.Contracts;

/// Blocks at `Level` on every page in every Space. A level that blocks turns
/// each catalog list on or off as it chooses, replacing the lists the person
/// turned themselves, whatever level came before; choosing the level in force
/// again restores its lists. Off blocks nothing, downloads no list, and leaves
/// the lists as they are; turning blocking back on from Off makes every list
/// it subscribes to due at once, so blocking starts with current lists.
public sealed record SetContentBlockingLevel(ContentBlockingLevel Level) : Intent {
    #region Actions - Content blocking

    internal override IReadOnlyList<Change> Route(OdeApp app) => app.ChangeFilters(() => {
        bool resumes = !app.Device.ContentBlockingLevel.BlocksContent && Level.BlocksContent;
        if (!app.Device.SetContentBlockingLevel(Level)) return false;
        app.Filters.SubscriptionsChanged();
        if (resumes) app.Filters.RefreshAll();
        return true;
    });

    #endregion
}
