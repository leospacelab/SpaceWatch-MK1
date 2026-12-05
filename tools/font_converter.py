#!/usr/bin/env python3
"""
Font Converter for TFT_eSPI
Converts TTF fonts to TFT_eSPI compatible C header files
This script generates bitmap fonts optimized for small displays
"""

import os
import sys
import urllib.request
import zipfile
from pathlib import Path

try:
    from PIL import Image, ImageDraw, ImageFont
except ImportError:
    print("ERROR: Pillow library required. Install with: pip install Pillow")
    sys.exit(1)


class TFTeFontConverter:
    """Convert TTF fonts to TFT_eSPI compatible C headers"""
    
    def __init__(self, font_path, font_size=24, chars="0123456789:"):
        """
        Initialize the converter
        
        Args:
            font_path: Path to TTF font file
            font_size: Font size in pixels
            chars: String of characters to convert
        """
        self.font_path = font_path
        self.font_size = font_size
        self.chars = chars
        self.font = None
        self.char_data = {}
        
    def load_font(self):
        """Load the TTF font"""
        try:
            self.font = ImageFont.truetype(self.font_path, self.font_size)
            print(f"✓ Font loaded: {self.font_path}")
        except Exception as e:
            print(f"ERROR: Failed to load font: {e}")
            sys.exit(1)
    
    def render_char(self, char):
        """
        Render a single character to bitmap
        Returns (width, height, bitmap_data)
        """
        # Create temporary image to measure
        temp_img = Image.new('1', (200, 200), color=0)
        temp_draw = ImageDraw.Draw(temp_img)
        bbox = temp_draw.textbbox((0, 0), char, font=self.font)
        
        width = bbox[2] - bbox[0]
        height = bbox[3] - bbox[1]
        
        if width == 0 or height == 0:
            width = max(width, 1)
            height = max(height, 1)
        
        # Add padding
        pad = 2
        img_width = width + pad * 2
        img_height = height + pad * 2
        
        # Render character
        img = Image.new('1', (img_width, img_height), color=0)
        draw = ImageDraw.Draw(img)
        draw.text((pad - bbox[0], pad - bbox[1]), char, font=self.font, fill=1)
        
        # Convert to bitmap bytes
        bitmap = []
        for y in range(img_height):
            for x in range(0, img_width, 8):
                byte = 0
                for bit in range(8):
                    if x + bit < img_width:
                        if img.getpixel((x + bit, y)):
                            byte |= (1 << bit)
                bitmap.append(byte)
        
        return width + pad * 2, img_height, bitmap
    
    def generate_header(self, header_name="OutfitSemiBold24"):
        """
        Generate C header file content
        
        Args:
            header_name: Name for the header variable
            
        Returns:
            String containing C header file content
        """
        self.load_font()
        
        header = []
        header.append(f"// Auto-generated TFT_eSPI font header")
        header.append(f"// Font: Outfit SemiBold")
        header.append(f"// Size: {self.font_size}px")
        header.append(f"// Characters: {self.chars}")
        header.append("")
        header.append(f"#ifndef __{header_name.upper()}_H__")
        header.append(f"#define __{header_name.upper()}_H__")
        header.append("")
        header.append("#include <stdint.h>")
        header.append("")
        
        # Character metadata
        char_metadata = []
        bitmap_data = []
        bitmap_offset = 0
        
        for char in self.chars:
            width, height, bitmap = self.render_char(char)
            char_code = ord(char)
            
            char_metadata.append({
                'char': char,
                'code': char_code,
                'width': width,
                'height': height,
                'offset': bitmap_offset,
                'size': len(bitmap)
            })
            
            bitmap_data.extend(bitmap)
            bitmap_offset += len(bitmap)
        
        # Bitmap data array
        header.append("// Font bitmap data")
        header.append(f"const uint8_t {header_name}_bitmap[] = {{")
        
        # Write bitmap in formatted lines (16 bytes per line)
        for i, byte in enumerate(bitmap_data):
            if i % 16 == 0:
                header.append("    ")
            header[-1] += f"0x{byte:02x}"
            if i < len(bitmap_data) - 1:
                header[-1] += ", "
            if (i + 1) % 16 == 0 and i < len(bitmap_data) - 1:
                header[-1] += ""
                header.append("")
        
        header.append("")
        header.append("};")
        header.append("")
        
        # Character info structure
        header.append("// Character metadata structure")
        header.append("typedef struct {")
        header.append("    uint8_t char_code;")
        header.append("    uint8_t width;")
        header.append("    uint8_t height;")
        header.append("    uint16_t bitmap_offset;")
        header.append("} CharInfo;")
        header.append("")
        
        # Character lookup table
        header.append("// Character lookup table")
        header.append(f"const CharInfo {header_name}_chars[] = {{")
        
        for meta in char_metadata:
            header.append(f"    {{{meta['code']}, {meta['width']}, {meta['height']}, {meta['offset']}}}, // '{meta['char']}'")
        
        header.append("};")
        header.append("")
        header.append(f"#define {header_name.upper()}_CHAR_COUNT {len(char_metadata)}")
        header.append(f"#define {header_name.upper()}_HEIGHT {self.font_size}")
        header.append("")
        header.append("#endif")
        
        return "\n".join(header)
    
    def save_header(self, output_path, header_name="OutfitSemiBold24"):
        """Save header file to disk"""
        content = self.generate_header(header_name)
        
        with open(output_path, 'w') as f:
            f.write(content)
        
        print(f"✓ Header file saved: {output_path}")
        return content


def download_outfit_font(output_dir="."):
    """
    Download Outfit font from Google Fonts
    
    Returns: Path to extracted SemiBold TTF file
    """
    print("Downloading Outfit font from Google Fonts...")
    
    try:
        # Google Fonts GitHub direct link for Outfit
        url = "https://github.com/google/fonts/raw/main/ofl/outfit/Outfit%5Bwght%5D.ttf"
        
        zip_path = os.path.join(output_dir, "outfit_font.ttf")
        
        urllib.request.urlretrieve(url, zip_path)
        print(f"✓ Font downloaded: {zip_path}")
        
        return zip_path
    except Exception as e:
        print(f"ERROR: Failed to download font: {e}")
        print("\nAlternative: Download manually from https://fonts.google.com/download?family=Outfit")
        return None


if __name__ == "__main__":
    # Example usage
    print("TFT_eSPI Font Converter")
    print("=" * 50)
    
    # Try to download font
    font_path = download_outfit_font()
    
    if font_path and os.path.exists(font_path):
        # Convert font
        converter = TFTeFontConverter(
            font_path,
            font_size=24,
            chars="0123456789: "
        )
        
        output_path = "OutfitSemiBold24.h"
        content = converter.save_header(output_path)
        
        print("\n" + "=" * 50)
        print("✓ Conversion complete!")
        print(f"✓ Output file: {output_path}")
    else:
        print("\nPlease provide the Outfit font TTF file manually.")
