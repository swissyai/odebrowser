using OdeCore.Application;

namespace OdeCore.Contracts;

/// Goes on from choosing browsers: with none chosen, to where tabs go when
/// setup asks that last, or else to setting up Spaces by hand; otherwise to
/// the review the flow still holds for the next chosen browser, which Back
/// left, or to reading that browser, which the platform then reads and hands
/// back in `ReviewImport`.
public sealed record ContinueImport() : SetupFlowIntent {
    #region Actions - Device

    /// The flow goes on from choosing browsers: to where tabs go or the manual
    /// setup when none is chosen, back to a review it holds, or to reading the
    /// next chosen browser.
    internal override void Apply(Device device, DeviceTurn turn) => device.ReviseFlow(turn.Changes, (chosen, session) => {
        var flow = Device.Idle(chosen);
        if (flow.Selected.Count == 0) {
            if (flow.Entry.IsGuided && device.Platform.ChoosesLayout)
                return flow with { Step = SetupStep.Layout, Phase = SetupPhase.Idle, Source = null, Failure = null };
            device.BeginSetup(flow.WorkspaceId, session, startsOver: false, flow.Look, turn.Changes, turn.Ids);
            return flow with { Step = SetupStep.ManualSetup, Phase = SetupPhase.Idle, Source = null, Failure = null };
        }
        var queue = flow.Queue is { Current: not null } current && current.Sources.Skip(current.Index).ToHashSet().SetEquals(flow.Selected)
            ? current : new SetupImportQueue([.. flow.Offered.Where(flow.Selected.Contains)], 0);
        // Back from a review keeps it: the same browser, still chosen, comes
        // back to the choices the person made rather than a fresh read.
        if (flow.Step == SetupStep.ImportBrowser && flow.Review is { } review && queue.Current == review.Source)
            return flow with { Queue = queue, Step = SetupStep.Review, Phase = SetupPhase.Reviewing, Failure = null };
        if (queue.Current is not { } source)
            return flow with {
                Queue = queue,
                Step = SetupStep.ImportBrowser,
                Phase = SetupPhase.Idle,
                Failure = new(SetupFailureReason.SourceUnavailable, null, null)
            };
        return flow with { Queue = queue, Step = SetupStep.ImportBrowser, Phase = SetupPhase.Reading, Source = source, Failure = null };
    });

    #endregion
}
