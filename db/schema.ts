import { integer, sqliteTable, text, index } from 'drizzle-orm/sqlite-core';
export const reviews = sqliteTable('reviews', {
  id: text('id').primaryKey(),
  status: text('status').notNull().default('visible'),
  moderationNote: text('moderation_note').notNull().default(''),
  moderatedAt: integer('moderated_at'),
  moderatedBy: text('moderated_by'),
  mealId: integer('meal_id').notNull(),
  rating: integer('rating').notNull(),
  content: text('content').notNull().default(''),
  authorHash: text('author_hash').notNull(),
  createdAt: integer('created_at').notNull(),
}, table => [index('reviews_meal_created').on(table.mealId, table.createdAt), index('reviews_author').on(table.authorHash)]);
export const dishes = sqliteTable('dishes', {
  id: integer('id').primaryKey({ autoIncrement: true }),
  status: text('status').notNull().default('pending'),
  reviewNote: text('review_note').notNull().default(''),
  reviewedAt: integer('reviewed_at'),
  reviewedBy: text('reviewed_by'),
  requestId: text('request_id').notNull().unique(),
  identityKey: text('identity_key').notNull().unique(),
  name: text('name').notNull(),
  priceCents: integer('price_cents').notNull(),
  hall: text('hall').notNull(),
  location: text('location').notNull(),
  category: text('category').notNull(),
  taste: text('taste').notNull().default('口味适中'),
  role: text('role').notNull(),
  launchedOn: text('launched_on'),
  notes: text('notes').notNull().default(''),
  authorHash: text('author_hash').notNull(),
  createdAt: integer('created_at').notNull(),
}, table => [index('dishes_created').on(table.createdAt)]);

export const rateLimits=sqliteTable('rate_limits',{
 key:text('key').primaryKey(),count:integer('count').notNull(),expiresAt:integer('expires_at').notNull()
});
export const reports=sqliteTable('reports',{
 id:text('id').primaryKey(),reviewId:text('review_id').notNull(),authorHash:text('author_hash').notNull(),reason:text('reason').notNull(),createdAt:integer('created_at').notNull()
},t=>[index('reports_review').on(t.reviewId)]);
export const auditLog=sqliteTable('audit_log',{
 id:text('id').primaryKey(),actor:text('actor').notNull(),action:text('action').notNull(),target:text('target').notNull(),note:text('note').notNull().default(''),createdAt:integer('created_at').notNull()
});
export const backupRuns=sqliteTable('backup_runs',{
 id:text('id').primaryKey(),status:text('status').notNull(),leaseAt:integer('lease_at').notNull(),objectKey:text('object_key'),error:text('error').notNull().default('')
});
