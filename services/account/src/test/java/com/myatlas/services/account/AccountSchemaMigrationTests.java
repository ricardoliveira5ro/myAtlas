package com.myatlas.services.account;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.time.Instant;
import java.time.temporal.ChronoUnit;
import java.sql.Timestamp;
import java.util.UUID;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.dao.DataIntegrityViolationException;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.DynamicPropertyRegistry;
import org.springframework.test.context.DynamicPropertySource;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;
import org.testcontainers.postgresql.PostgreSQLContainer;
import org.testcontainers.utility.DockerImageName;

/**
 * Checks that the V2 account schema applies and that its constraints reject
 * invalid rows. Each test covers one rule.
 */
@Testcontainers
@SpringBootTest
class AccountSchemaMigrationTests {

	@Container
	static final PostgreSQLContainer POSTGRES = new PostgreSQLContainer(
			DockerImageName.parse("postgis/postgis:18-3.6").asCompatibleSubstituteFor("postgres"))
			.withDatabaseName("account_db").withUsername("account").withPassword("account_test_password");

	@DynamicPropertySource
	static void databaseProperties(DynamicPropertyRegistry registry) {
		registry.add("spring.datasource.url", POSTGRES::getJdbcUrl);
		registry.add("spring.datasource.username", POSTGRES::getUsername);
		registry.add("spring.datasource.password", POSTGRES::getPassword);
	}

	@Autowired
	JdbcTemplate jdbcTemplate;

	@BeforeEach
	void clearTables() {
		jdbcTemplate.update("DELETE FROM deletion_jobs");
		jdbcTemplate.update("DELETE FROM handle_history");
		jdbcTemplate.update("DELETE FROM refresh_sessions");
		jdbcTemplate.update("DELETE FROM account_tokens");
		jdbcTemplate.update("DELETE FROM accounts");
	}

	@Test
	void acceptsAValidAccount() {
		UUID id = insertAccount("ana@example.com", "ana", "ACTIVE");

		String status = jdbcTemplate.queryForObject("SELECT status FROM accounts WHERE id = ?", String.class, id);
		assertThat(status).isEqualTo("ACTIVE");
	}

	@Test
	void rejectsADuplicateNormalizedHandle() {
		insertAccount("ana@example.com", "ana", "ACTIVE");

		assertThatThrownBy(() -> insertAccount("other@example.com", "ana", "ACTIVE"))
				.isInstanceOf(DataIntegrityViolationException.class);
	}

	@Test
	void rejectsADuplicateNormalizedEmail() {
		insertAccount("ana@example.com", "ana", "ACTIVE");

		assertThatThrownBy(() -> insertAccount("ana@example.com", "ana-2", "ACTIVE"))
				.isInstanceOf(DataIntegrityViolationException.class);
	}

	@Test
	void rejectsAnUnknownStatus() {
		assertThatThrownBy(() -> insertAccount("ana@example.com", "ana", "BANNED"))
				.isInstanceOf(DataIntegrityViolationException.class);
	}

	@Test
	void rejectsALiveAccountWithoutEmail() {
		assertThatThrownBy(() -> insertAccount(null, "ana", "ACTIVE"))
				.isInstanceOf(DataIntegrityViolationException.class);
	}

	@Test
	void allowsADeletedTombstoneWithoutEmailOrPassword() {
		UUID id = UUID.randomUUID();
		jdbcTemplate.update("""
				INSERT INTO accounts (id, email_normalized, password_hash, handle, handle_normalized, status)
				VALUES (?, NULL, NULL, 'gone', 'gone', 'DELETED')
				""", id);

		Integer rows = jdbcTemplate.queryForObject("SELECT COUNT(*) FROM accounts WHERE id = ?", Integer.class, id);
		assertThat(rows).isEqualTo(1);
	}

	@Test
	void rejectsATokenForAnUnknownAccount() {
		assertThatThrownBy(() -> jdbcTemplate.update("""
				INSERT INTO account_tokens (id, account_id, purpose, token_hash, expires_at)
				VALUES (?, ?, 'VERIFY_EMAIL', ?, ?)
				""", UUID.randomUUID(), UUID.randomUUID(), new byte[32], inOneDay()))
				.isInstanceOf(DataIntegrityViolationException.class);
	}

	@Test
	void rejectsATokenHashThatIsNotThirtyTwoBytes() {
		UUID accountId = insertAccount("ana@example.com", "ana", "PENDING_VERIFICATION");

		assertThatThrownBy(() -> jdbcTemplate.update("""
				INSERT INTO account_tokens (id, account_id, purpose, token_hash, expires_at)
				VALUES (?, ?, 'VERIFY_EMAIL', ?, ?)
				""", UUID.randomUUID(), accountId, new byte[16], inOneDay()))
				.isInstanceOf(DataIntegrityViolationException.class);
	}

	@Test
	void rejectsASecondDeletionJobForTheSameTarget() {
		UUID accountId = insertAccount("ana@example.com", "ana", "DELETION_PENDING");
		String insertJob = "INSERT INTO deletion_jobs (id, account_id, target_service) VALUES (?, ?, 'atlas')";
		jdbcTemplate.update(insertJob, UUID.randomUUID(), accountId);

		assertThatThrownBy(() -> jdbcTemplate.update(insertJob, UUID.randomUUID(), accountId))
				.isInstanceOf(DataIntegrityViolationException.class);
	}

	private UUID insertAccount(String email, String handle, String status) {
		UUID id = UUID.randomUUID();
		jdbcTemplate.update("""
				INSERT INTO accounts (id, email_normalized, password_hash, handle, handle_normalized, status)
				VALUES (?, ?, 'test-hash', ?, ?, ?)
				""", id, email, handle, handle, status);
		return id;
	}

	private static Timestamp inOneDay() {
		return Timestamp.from(Instant.now().plus(1, ChronoUnit.DAYS));
	}
}
