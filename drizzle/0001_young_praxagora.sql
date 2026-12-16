CREATE TABLE `dishes` (
	`id` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`request_id` text NOT NULL,
	`identity_key` text NOT NULL,
	`name` text NOT NULL,
	`price_cents` integer NOT NULL,
	`hall` text NOT NULL,
	`location` text NOT NULL,
	`category` text NOT NULL,
	`taste` text DEFAULT '口味适中' NOT NULL,
	`role` text NOT NULL,
	`launched_on` text,
	`notes` text DEFAULT '' NOT NULL,
	`author_hash` text NOT NULL,
	`created_at` integer NOT NULL
);
--> statement-breakpoint
CREATE UNIQUE INDEX `dishes_request_id_unique` ON `dishes` (`request_id`);--> statement-breakpoint
CREATE UNIQUE INDEX `dishes_identity_key_unique` ON `dishes` (`identity_key`);--> statement-breakpoint
CREATE INDEX `dishes_created` ON `dishes` (`created_at`);