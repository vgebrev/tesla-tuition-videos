using System;
using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace TTV.Web.Auth.Data.Migrations.IdentityServer.PersistedGrantDb
{
    /// <inheritdoc />
    public partial class UpdateDuendeIdentityServerv8 : Migration
    {
        /// <inheritdoc />
        protected override void Up(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.CreateTable(
                name: "SamlLogoutSessions",
                schema: "auth_ops",
                columns: table => new
                {
                    Id = table.Column<long>(type: "bigint", nullable: false)
                        .Annotation("SqlServer:Identity", "1, 1"),
                    LogoutId = table.Column<string>(type: "nvarchar(200)", maxLength: 200, nullable: false),
                    SerializedSession = table.Column<string>(type: "nvarchar(max)", nullable: false),
                    ExpiresAtUtc = table.Column<DateTime>(type: "datetime2", nullable: false),
                    Version = table.Column<long>(type: "bigint", nullable: false)
                },
                constraints: table =>
                {
                    table.PrimaryKey("PK_SamlLogoutSessions", x => x.Id);
                });

            migrationBuilder.CreateTable(
                name: "SamlSigninStates",
                schema: "auth_ops",
                columns: table => new
                {
                    Id = table.Column<long>(type: "bigint", nullable: false)
                        .Annotation("SqlServer:Identity", "1, 1"),
                    StateId = table.Column<Guid>(type: "uniqueidentifier", nullable: false),
                    SerializedState = table.Column<string>(type: "nvarchar(max)", nullable: false),
                    ExpiresAtUtc = table.Column<DateTime>(type: "datetime2", nullable: false),
                    ServiceProviderEntityId = table.Column<string>(type: "nvarchar(200)", maxLength: 200, nullable: false)
                },
                constraints: table =>
                {
                    table.PrimaryKey("PK_SamlSigninStates", x => x.Id);
                });

            migrationBuilder.CreateTable(
                name: "SamlLogoutSessionRequestIndices",
                schema: "auth_ops",
                columns: table => new
                {
                    Id = table.Column<long>(type: "bigint", nullable: false)
                        .Annotation("SqlServer:Identity", "1, 1"),
                    RequestId = table.Column<string>(type: "nvarchar(200)", maxLength: 200, nullable: false),
                    SamlLogoutSessionId = table.Column<long>(type: "bigint", nullable: false)
                },
                constraints: table =>
                {
                    table.PrimaryKey("PK_SamlLogoutSessionRequestIndices", x => x.Id);
                    table.ForeignKey(
                        name: "FK_SamlLogoutSessionRequestIndices_SamlLogoutSessions_SamlLogoutSessionId",
                        column: x => x.SamlLogoutSessionId,
                        principalSchema: "auth_ops",
                        principalTable: "SamlLogoutSessions",
                        principalColumn: "Id",
                        onDelete: ReferentialAction.Cascade);
                });

            migrationBuilder.CreateIndex(
                name: "IX_SamlLogoutSessionRequestIndices_RequestId",
                schema: "auth_ops",
                table: "SamlLogoutSessionRequestIndices",
                column: "RequestId",
                unique: true);

            migrationBuilder.CreateIndex(
                name: "IX_SamlLogoutSessionRequestIndices_SamlLogoutSessionId",
                schema: "auth_ops",
                table: "SamlLogoutSessionRequestIndices",
                column: "SamlLogoutSessionId");

            migrationBuilder.CreateIndex(
                name: "IX_SamlLogoutSessions_ExpiresAtUtc",
                schema: "auth_ops",
                table: "SamlLogoutSessions",
                column: "ExpiresAtUtc");

            migrationBuilder.CreateIndex(
                name: "IX_SamlLogoutSessions_LogoutId",
                schema: "auth_ops",
                table: "SamlLogoutSessions",
                column: "LogoutId",
                unique: true);

            migrationBuilder.CreateIndex(
                name: "IX_SamlSigninStates_ExpiresAtUtc",
                schema: "auth_ops",
                table: "SamlSigninStates",
                column: "ExpiresAtUtc");

            migrationBuilder.CreateIndex(
                name: "IX_SamlSigninStates_StateId",
                schema: "auth_ops",
                table: "SamlSigninStates",
                column: "StateId",
                unique: true);
        }

        /// <inheritdoc />
        protected override void Down(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.DropTable(
                name: "SamlLogoutSessionRequestIndices",
                schema: "auth_ops");

            migrationBuilder.DropTable(
                name: "SamlSigninStates",
                schema: "auth_ops");

            migrationBuilder.DropTable(
                name: "SamlLogoutSessions",
                schema: "auth_ops");
        }
    }
}
