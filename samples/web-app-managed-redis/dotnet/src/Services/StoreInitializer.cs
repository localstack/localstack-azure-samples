namespace VacationPlanner.Services;

/// <summary>
/// Runs <see cref="IActivityStore.InitializeAsync"/> in the background at startup, with a bounded retry. The app serves
/// requests meanwhile, and keeps running when the backing service is still unreachable after the last attempt: the
/// failure is logged, the store's connection keeps reconnecting, and <c>GET /health</c> answers 503 until it is up.
/// </summary>
public sealed class StoreInitializer(
    IActivityStore store,
    ILogger<StoreInitializer> logger,
    int attempts = 1,
    TimeSpan delay = default) : BackgroundService
{
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        // Let the host go on starting the server before the first attempt
        await Task.Yield();

        for (var attempt = 1; attempt <= attempts; attempt++)
        {
            try
            {
                await store.InitializeAsync(stoppingToken);
                logger.LogInformation("Activity store initialized after {Attempts} attempt(s).", attempt);
                return;
            }
            catch (OperationCanceledException) when (stoppingToken.IsCancellationRequested)
            {
                return;
            }
            catch (Exception ex) when (attempt < attempts)
            {
                logger.LogWarning(ex, "Activity store not ready (attempt {Attempt}/{Attempts}); retrying in {Delay}s.",
                    attempt, attempts, delay.TotalSeconds);
                await Task.Delay(delay, stoppingToken);
            }
            catch (Exception ex)
            {
                logger.LogError(ex,
                    "Activity store not ready after {Attempts} attempt(s); the app keeps running, its connection keeps " +
                    "reconnecting, and GET /health answers 503 until the store answers.", attempts);
            }
        }
    }
}
