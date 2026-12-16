ALTER TABLE `dishes` ADD `status` text DEFAULT 'pending' NOT NULL;--> statement-breakpoint
ALTER TABLE `dishes` ADD `review_note` text DEFAULT '' NOT NULL;--> statement-breakpoint
ALTER TABLE `dishes` ADD `reviewed_at` integer;--> statement-breakpoint
ALTER TABLE `dishes` ADD `reviewed_by` text;