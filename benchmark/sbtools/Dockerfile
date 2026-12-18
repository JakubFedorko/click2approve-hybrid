FROM mcr.microsoft.com/dotnet/sdk:8.0 AS build-env
WORKDIR /src
COPY sbtools.csproj Program.cs ./
RUN dotnet publish sbtools.csproj -c Release -o /app

FROM mcr.microsoft.com/dotnet/runtime:8.0
WORKDIR /app
COPY --from=build-env /app .
ENTRYPOINT ["dotnet", "/app/sbtools.dll"]
