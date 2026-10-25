using Azure.Storage.Blobs;
using Click2Approve.WebApi.Exceptions;

namespace Click2Approve.WebApi.Services.StoreService;

public class BlobStoreService(BlobContainerClient containerClient, ILogger<BlobStoreService> logger) : IStoreService
{
    private readonly BlobContainerClient _containerClient = containerClient;
    private readonly ILogger<BlobStoreService> _logger = logger;

    public async Task AddFileAsync(string path, byte[] bytes, CancellationToken cancellationToken)
    {
        try
        {
            var blobClient = _containerClient.GetBlobClient(path);
            using var stream = new MemoryStream(bytes);
            await blobClient.UploadAsync(stream, overwrite: false, cancellationToken: cancellationToken);
        }
        catch (Exception e)
        {
            throw new FileCreateException(path, e);
        }
    }

    public void DeleteFile(string path)
    {
        try
        {
            var blobClient = _containerClient.GetBlobClient(path);
            blobClient.DeleteIfExists();
        }
        catch (Exception e)
        {
            throw new FileDeleteException(path, e);
        }
    }

    public async Task<byte[]> GetFileAsync(string path, CancellationToken cancellationToken)
    {
        try
        {
            var blobClient = _containerClient.GetBlobClient(path);
            var response = await blobClient.DownloadContentAsync(cancellationToken);
            return response.Value.Content.ToArray();
        }
        catch (Exception e)
        {
            throw new FileReadException(path, e);
        }
    }
}
