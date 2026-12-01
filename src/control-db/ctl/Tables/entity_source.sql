-- Silver sources read by an entity. is_driver marks the driving table.
-- source_object = the producer table as known by the Bronze->Silver framework (lh_silver.<schema>.<table>).
CREATE TABLE [ctl].[entity_source]
(
    [entity_id]     int           NOT NULL,
    [source_object] nvarchar(256) NOT NULL,
    [is_driver]     bit           NOT NULL CONSTRAINT [DF_src_driver] DEFAULT (0),
    CONSTRAINT [PK_entity_source] PRIMARY KEY CLUSTERED ([entity_id], [source_object]),
    CONSTRAINT [FK_src_entity] FOREIGN KEY ([entity_id]) REFERENCES [ctl].[entity] ([entity_id])
);
GO
