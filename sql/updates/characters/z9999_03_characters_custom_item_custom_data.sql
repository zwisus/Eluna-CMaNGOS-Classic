-- Custom per-item-instance data table.
-- Used by the ItemAffix system: custom_data stores the affix bitmask
-- (bit 0..31 -> affix ids 1001..1032), persisted across restarts.
CREATE TABLE IF NOT EXISTS `item_custom_data` (
  `item_guid` int(10) unsigned NOT NULL,
  `custom_data` int(10) unsigned NOT NULL DEFAULT '0',
  PRIMARY KEY (`item_guid`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8;
