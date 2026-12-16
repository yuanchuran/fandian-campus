CREATE TABLE `reviews` (
	`id` text PRIMARY KEY NOT NULL,
	`meal_id` integer NOT NULL,
	`rating` integer NOT NULL,
	`content` text DEFAULT '' NOT NULL,
	`author_hash` text NOT NULL,
	`created_at` integer NOT NULL
);
--> statement-breakpoint
CREATE INDEX `reviews_meal_created` ON `reviews` (`meal_id`,`created_at`);--> statement-breakpoint
CREATE INDEX `reviews_author` ON `reviews` (`author_hash`);